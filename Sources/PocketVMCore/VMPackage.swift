import Compression
import Foundation
import Virtualization
import zlib

/// What a `.pocketvm` file contains, readable without importing it.
public struct PackageInfo: Equatable, Sendable {
    public let name: String
    public let os: GuestOS
    public let cpuCount: Int
    public let memoryGB: Int
    public let diskGB: Int
    /// Disk space the VM uses on this Mac right after import. Enforced during import.
    public let dataBytes: UInt64

    public var neededFreeGB: Int { Int((dataBytes + bytesPerGB - 1) / bytesPerGB) + 2 }
}

struct PackageHeader: Codable {
    struct File: Codable {
        var name: String
        var size: Int
        var crc: UInt32
    }

    var formatVersion: Int
    var name: String
    var os: GuestOS
    var cpuCount: Int
    var memoryGB: Int
    var diskGB: Int
    var diskBytes: UInt64
    var chunkSize: Int
    var files: [File]
}

/// A whole VM in one file, for sharing on a USB stick.
///
/// Layout (format 2):
///   magic "PVMPKG2\n" · header length · header JSON · header CRC · small files ·
///   disk chunk records (index, raw length, stored length, CRC, payload) · trailer (end marker, chunk count, data bytes)
///
/// Only disk chunks that contain data are stored (LZFSE-compressed), so empty disk space costs nothing in
/// the file and stays empty after import. Everything is checksummed: the header, each small file, and each
/// chunk together with its position, so a bit flipped by a bad USB stick is noticed instead of imported.
///
/// The file never contains the source VM's id, MAC address, or machine identifier;
/// every import gets fresh ones. Files from other people are untrusted input: every size and offset is
/// bounds-checked, and an import can never write more than the amount its trailer declared up front.
public enum VMPackage {
    public static let fileExtension = "cove"

    static let magicPrefix = Data("PVMPKG".utf8)
    static let magic = Data("PVMPKG2\n".utf8)
    static let formatVersion = 2
    static let chunkSize = 4 * 1024 * 1024
    static let endMarker = UInt64.max
    static let trailerSize = 24
    static let recordHeaderSize = 20
    static let maxHeaderSize = 1 << 20
    static let maxSmallFileSize = 128 * 1024 * 1024
    static let maxNameLength = 80
    static let batchSize = 8

    static let smallFiles = ["HardwareModel", "AuxiliaryStorage"]

    // MARK: Export

    /// Writes a stopped, fully installed VM to `destination`. Leaves no file behind on failure or cancel,
    /// and an older file at `destination` is only replaced once the new one is complete.
    public static func export(bundle: VMBundle, config: VMConfig, to destination: URL,
                              progress: @escaping (Double) -> Void,
                              isCancelled: @escaping () -> Bool = { false }) throws {
        do {
            try write(bundle: bundle, config: config, to: destination, progress: progress, isCancelled: isCancelled)
        } catch let error as PocketVMError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            switch posixCode(of: error) {
            case ENOSPC, EDQUOT: throw PocketVMError.destinationFull
            case EFBIG: throw PocketVMError.destinationFileTooBig
            default: throw error
            }
        }
    }

    private static func write(bundle: VMBundle, config: VMConfig, to destination: URL,
                              progress: @escaping (Double) -> Void,
                              isCancelled: @escaping () -> Bool) throws {
        guard config.installed else { throw PocketVMError.installIncomplete }
        let fm = FileManager.default
        var files: [PackageHeader.File] = []
        var fileData: [Data] = []
        for name in smallFiles {
            guard let data = try? Data(contentsOf: bundle.url.appending(path: name)), !data.isEmpty else {
                throw PocketVMError.missingFile(name)
            }
            files.append(.init(name: name, size: data.count, crc: checksum(data)))
            fileData.append(data)
        }
        let disk = open(bundle.diskURL.path, O_RDONLY)
        guard disk >= 0 else { throw PocketVMError.missingFile("disk.img") }
        defer { close(disk) }
        var before = stat()
        guard fstat(disk, &before) == 0 else { throw posixError() }
        let diskBytes = UInt64(before.st_size)

        let header = PackageHeader(formatVersion: formatVersion, name: config.name, os: config.os,
                                   cpuCount: config.cpuCount, memoryGB: config.memoryGB,
                                   diskGB: Int((diskBytes + bytesPerGB - 1) / bytesPerGB),
                                   diskBytes: diskBytes, chunkSize: chunkSize, files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let headerData = try encoder.encode(header)

        let partial = destination.appendingPathExtension("partial")
        guard fm.createFile(atPath: partial.path, contents: nil), let out = FileHandle(forWritingAtPath: partial.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
        }
        var finished = false
        defer {
            try? out.close()
            if !finished { try? fm.removeItem(at: partial) }
        }

        try out.write(contentsOf: magic + le(UInt32(headerData.count)) + headerData + le(checksum(headerData)))
        for data in fileData { try out.write(contentsOf: data) }

        let chunk = UInt64(chunkSize)
        let allocated = max(UInt64(before.st_blocks) * 512, 1)
        var examined: UInt64 = 0
        var chunkCount: UInt64 = 0
        var dataBytes: UInt64 = 0
        var batch: [UInt64] = []

        func flush() throws {
            guard !batch.isEmpty else { return }
            if isCancelled() { throw CancellationError() }
            let indices = batch
            let results = UnsafeMutablePointer<EncodedChunk?>.allocate(capacity: indices.count)
            results.initialize(repeating: nil, count: indices.count)
            defer { results.deinitialize(count: indices.count); results.deallocate() }
            DispatchQueue.concurrentPerform(iterations: indices.count) { i in
                results[i] = encodeChunk(disk: disk, index: indices[i], diskBytes: diskBytes)
            }
            for i in 0..<indices.count {
                switch results[i] {
                case .none, .failed: throw PocketVMError.diskReadFailed
                case .empty: break
                case let .data(rawLength, crc, payload):
                    try out.write(contentsOf: le(indices[i]) + le(UInt32(rawLength)) + le(UInt32(payload.count)) + le(crc))
                    try out.write(contentsOf: payload)
                    chunkCount += 1
                    dataBytes += UInt64(rawLength)
                }
            }
            examined += UInt64(indices.count) * chunk
            progress(min(1, Double(examined) / Double(allocated)))
            batch.removeAll(keepingCapacity: true)
        }

        // Read only the parts of the sparse disk that hold data.
        let ranges = dataChunkRanges(diskBytes: diskBytes, chunk: chunk,
                                     seekData: { seek(disk, $0, SEEK_DATA) }, seekHole: { seek(disk, $0, SEEK_HOLE) })
        for range in ranges {
            for index in range {
                batch.append(index)
                if batch.count == batchSize { try flush() }
            }
        }
        try flush()
        if isCancelled() { throw CancellationError() }

        // A disk that changed while we read it (the VM was started mid-export) would give a torn copy.
        var after = stat()
        guard fstat(disk, &after) == 0 else { throw posixError() }
        guard after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw PocketVMError.vmChangedDuringExport
        }

        try out.write(contentsOf: le(endMarker) + le(chunkCount) + le(dataBytes))
        try out.synchronize()
        try out.close()
        // rename(2) swaps the finished file into place in one step, so an older export is never lost.
        guard rename(partial.path, destination.path) == 0 else { throw posixError() }
        finished = true
        progress(1)
    }

    /// An answer from the filesystem about where data or a hole starts.
    enum Seek: Equatable, Sendable {
        case at(UInt64)
        case end      // nothing further (ENXIO)
        case failed   // the filesystem can't say
    }

    private static func seek(_ fd: Int32, _ offset: UInt64, _ whence: Int32) -> Seek {
        let result = lseek(fd, off_t(offset), whence)
        if result >= 0 { return .at(UInt64(result)) }
        return errno == ENXIO ? .end : .failed
    }

    /// The chunks that may hold data, from the filesystem's hole map, in increasing order without overlap.
    /// It only ever skips what the filesystem clearly reported as empty: any answer that doesn't add up
    /// (data "found" behind the question or beyond the disk, a hole at or before the data it follows)
    /// makes everything from that point on count as data.
    static func dataChunkRanges(diskBytes: UInt64, chunk: UInt64,
                                seekData: (UInt64) -> Seek, seekHole: (UInt64) -> Seek) -> [ClosedRange<UInt64>] {
        guard diskBytes > 0, chunk > 0 else { return [] }
        let lastChunk = (diskBytes - 1) / chunk
        var ranges: [ClosedRange<UInt64>] = []
        var next: UInt64 = 0 // first chunk not yet covered
        var offset: UInt64 = 0

        func takeTheRest(from first: UInt64) -> [ClosedRange<UInt64>] {
            let start = max(first, next)
            return start <= lastChunk ? ranges + [start...lastChunk] : ranges
        }

        while offset < diskBytes {
            guard case let .at(dataStart) = seekData(offset) else {
                return seekData(offset) == .end ? ranges : takeTheRest(from: next)
            }
            guard dataStart >= offset, dataStart < diskBytes else { return takeTheRest(from: next) }
            var dataEnd = diskBytes
            switch seekHole(dataStart) {
            case let .at(hole):
                guard hole > dataStart else { return takeTheRest(from: dataStart / chunk) }
                dataEnd = min(hole, diskBytes)
            case .end, .failed:
                break // no hole reported after this data: it runs to the end
            }
            let first = max(dataStart / chunk, next)
            let last = (dataEnd - 1) / chunk
            if first <= last {
                ranges.append(first...last)
                next = last + 1
            }
            offset = dataEnd
        }
        return ranges
    }

    private enum EncodedChunk {
        case empty
        case data(rawLength: Int, crc: UInt32, payload: Data)
        case failed
    }

    private static func encodeChunk(disk: Int32, index: UInt64, diskBytes: UInt64) -> EncodedChunk {
        let start = index * UInt64(chunkSize)
        let length = Int(min(UInt64(chunkSize), diskBytes - start))
        let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: length)
        defer { raw.deallocate() }
        var done = 0
        while done < length {
            let n = pread(disk, raw + done, length - done, off_t(start) + off_t(done))
            if n <= 0 { return .failed }
            done += n
        }
        if raw[0] == 0, length == 1 || memcmp(raw, raw + 1, length - 1) == 0 { return .empty }
        let crc = chunkChecksum(index: index, raw: raw, length: length)
        let packed = UnsafeMutablePointer<UInt8>.allocate(capacity: length)
        defer { packed.deallocate() }
        let size = compression_encode_buffer(packed, length, raw, length, nil, COMPRESSION_LZFSE)
        if size > 0, size < length {
            return .data(rawLength: length, crc: crc, payload: Data(bytes: packed, count: size))
        }
        return .data(rawLength: length, crc: crc, payload: Data(bytes: raw, count: length)) // stored as-is
    }

    // MARK: Import

    /// Opens a package and checks everything that can be checked without copying the disk:
    /// format, checksums of the header and small files, and (for macOS VMs) whether this Mac can run it.
    public static func readInfo(at url: URL) throws -> PackageInfo {
        let reader = try Reader(url: url)
        defer { reader.close() }
        _ = try reader.readSmallFiles()
        return reader.info
    }

    /// Copies a packaged VM into `library` with a fresh id, MAC address and machine identifier.
    /// CPU and memory are lowered to fit this Mac. Leaves nothing behind on failure or cancel.
    public static func importPackage(at url: URL, into library: VMLibrary, host: HostLimits = HostInfo.current,
                                     freeGB: Int? = nil, progress: @escaping (Double) -> Void,
                                     isCancelled: @escaping () -> Bool = { false }) throws -> VMConfig {
        let reader = try Reader(url: url)
        defer { reader.close() }
        let header = reader.header
        let smallFiles = try reader.readSmallFiles() // verified before anything is created
        var config = library.newConfig(name: sanitizedName(header.name),
                                       cpu: HostInfo.clamp(header.cpuCount, HostInfo.cpuRange(host: host)),
                                       memoryGB: HostInfo.clamp(header.memoryGB, HostInfo.memoryRange(host: host)),
                                       diskGB: header.diskGB)
        let bundle = try library.prepareBundle(for: config, freeGB: freeGB, neededGB: reader.info.neededFreeGB)
        do {
            if isCancelled() { throw CancellationError() }
            guard truncate(bundle.diskURL.path, off_t(header.diskBytes)) == 0 else { throw posixError() }
            for (file, data) in zip(header.files, smallFiles) {
                try data.write(to: bundle.url.appending(path: file.name))
            }

            let disk = open(bundle.diskURL.path, O_WRONLY)
            guard disk >= 0 else { throw posixError() }
            defer { close(disk) }
            let chunk = UInt64(header.chunkSize)
            let chunkLimit = (header.diskBytes + chunk - 1) / chunk
            var previous: UInt64?
            var count: UInt64 = 0
            var written: UInt64 = 0
            let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: header.chunkSize)
            defer { raw.deallocate() }

            while true {
                if isCancelled() { throw CancellationError() }
                let record = try reader.read(recordHeaderSize)
                let index: UInt64 = record.le(at: 0)
                if index == endMarker {
                    // The real end marker is the start of the trailer; one anywhere else means junk follows.
                    guard reader.isInsideTrailer else { throw damaged }
                    break
                }
                let rawLength = Int(record.le(at: 8) as UInt32)
                let storedLength = Int(record.le(at: 12) as UInt32)
                let crc: UInt32 = record.le(at: 16)
                guard index < chunkLimit, previous.map({ index > $0 }) ?? true,
                      rawLength >= 1, rawLength <= header.chunkSize,
                      index * chunk + UInt64(rawLength) <= header.diskBytes,
                      storedLength >= 1, storedLength <= rawLength else {
                    throw damaged
                }
                previous = index
                // Never write more than the file declared up front: the free-space check was based on it.
                written += UInt64(rawLength)
                guard written <= reader.dataBytes else { throw damaged }
                let payload = try reader.read(storedLength)
                let ok: Bool = payload.withUnsafeBytes { source in
                    let bytes = source.bindMemory(to: UInt8.self).baseAddress!
                    if storedLength == rawLength {
                        memcpy(raw, bytes, rawLength)
                    } else if compression_decode_buffer(raw, rawLength, bytes, storedLength, nil, COMPRESSION_LZFSE) != rawLength {
                        return false
                    }
                    return chunkChecksum(index: index, raw: raw, length: rawLength) == crc
                }
                guard ok else { throw damaged }
                var done = 0
                while done < rawLength {
                    let n = pwrite(disk, raw + done, rawLength - done, off_t(index * chunk) + off_t(done))
                    if n <= 0 { throw posixError() }
                    done += n
                }
                count += 1
                progress(reader.fractionRead)
            }
            guard count == reader.chunkCount, written == reader.dataBytes else { throw damaged }

            try VZMacMachineIdentifier().dataRepresentation.write(to: bundle.machineIdentifierURL)
            config.installed = true
            try bundle.save(config)
            progress(1)
            return config
        } catch {
            library.removeBundle(id: config.id)
            if [ENOSPC, EDQUOT].contains(posixCode(of: error)) {
                // The space ran out after the up-front check (something else filled the disk meanwhile).
                throw PocketVMError.notEnoughDisk(neededGB: reader.info.neededFreeGB,
                                                  freeGB: HostInfo.freeDiskGB(at: library.rootURL))
            }
            throw error
        }
    }

    /// A name from someone else's file: one line, no invisible or direction-flipping characters, sensible length.
    static func sanitizedName(_ name: String) -> String {
        let banned = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
            .union(CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}"))
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { !banned.contains($0) }))
        return String(cleaned.trimmingCharacters(in: .whitespaces).prefix(maxNameLength))
    }

    private static let damaged = PocketVMError.badPackage("It is damaged. If it came from a USB stick, try copying it again.")
    private static let incomplete = PocketVMError.badPackage("It is incomplete. If it came from a USB stick, try copying it again.")
    private static let notOurs = PocketVMError.badPackage("It isn't a Cove file.")
    private static let otherVersion = PocketVMError.badPackage("It was made by a different version of Cove. Use the Cove that came with the file.")

    /// Opens a package and validates its magic, header and trailer before anything is written.
    private final class Reader {
        let header: PackageHeader
        let info: PackageInfo
        let chunkCount: UInt64
        let dataBytes: UInt64
        private let handle: FileHandle
        private let fileSize: UInt64
        private let bodyEnd: UInt64
        private var position: UInt64 = 0

        init(url: URL) throws {
            guard let handle = try? FileHandle(forReadingFrom: url),
                  let size = try? handle.seekToEnd() else {
                throw PocketVMError.badPackage("It can't be opened.")
            }
            self.handle = handle
            fileSize = size
            guard size >= UInt64(magic.count) else { throw notOurs }
            try handle.seek(toOffset: 0)
            guard let found = try handle.read(upToCount: magic.count), found.prefix(magicPrefix.count) == magicPrefix else {
                throw notOurs
            }
            guard found == magic else { throw otherVersion }
            let minimum = UInt64(magic.count + 4 + 4 + trailerSize)
            guard size >= minimum else { throw incomplete }

            guard let lengthData = try handle.read(upToCount: 4), lengthData.count == 4 else { throw incomplete }
            let headerLength = UInt64(lengthData.le(at: 0) as UInt32)
            guard headerLength <= UInt64(maxHeaderSize), minimum + headerLength <= size,
                  let headerData = try handle.read(upToCount: Int(headerLength)), headerData.count == Int(headerLength),
                  let crcData = try handle.read(upToCount: 4), crcData.count == 4 else {
                throw incomplete
            }
            guard checksum(headerData) == (crcData.le(at: 0) as UInt32),
                  let header = try? JSONDecoder().decode(PackageHeader.self, from: headerData) else { throw damaged }
            guard header.formatVersion == formatVersion else { throw otherVersion }
            let gigabytes = (header.diskBytes + bytesPerGB - 1) / bytesPerGB
            guard header.files.map(\.name) == smallFiles,
                  header.files.allSatisfy({ $0.size >= 1 && $0.size <= maxSmallFileSize }),
                  header.chunkSize >= 64 * 1024, header.chunkSize <= 64 * 1024 * 1024,
                  header.diskBytes >= 512, header.diskBytes % 512 == 0,
                  header.diskGB >= 1, UInt64(header.diskGB) == gigabytes,
                  header.diskGB <= HostInfo.diskRange.upperBound,
                  header.cpuCount >= 1, header.cpuCount <= 1024, header.memoryGB >= 1, header.memoryGB <= 4096 else {
                throw damaged
            }
            self.header = header
            position = UInt64(magic.count) + 4 + headerLength + 4
            bodyEnd = size - UInt64(trailerSize)
            let smallTotal = header.files.reduce(UInt64(0)) { $0 + UInt64($1.size) }
            guard position + smallTotal <= bodyEnd else { throw incomplete }

            // The trailer is written last, so a file cut short by an interrupted copy has no valid one.
            try handle.seek(toOffset: bodyEnd)
            guard let trailer = try handle.read(upToCount: trailerSize), trailer.count == trailerSize,
                  (trailer.le(at: 0) as UInt64) == endMarker else { throw incomplete }
            chunkCount = trailer.le(at: 8)
            dataBytes = trailer.le(at: 16)
            guard dataBytes <= header.diskBytes else { throw damaged }
            info = PackageInfo(name: sanitizedName(header.name), os: header.os, cpuCount: header.cpuCount,
                               memoryGB: header.memoryGB, diskGB: header.diskGB, dataBytes: dataBytes)
            try handle.seek(toOffset: position)
        }

        /// Reads the small files (they follow the header), checks their checksums and that this Mac
        /// can run the VM's hardware model. Call once, before reading chunk records.
        func readSmallFiles() throws -> [Data] {
            var result: [Data] = []
            for file in header.files {
                let data = try read(file.size)
                guard checksum(data) == file.crc else { throw damaged }
                result.append(data)
            }
            guard let model = VZMacHardwareModel(dataRepresentation: result[0]), model.isSupported else {
                throw PocketVMError.unsupportedMacVM
            }
            return result
        }

        /// Reads exactly `count` bytes, including the final end-of-chunks marker inside the trailer.
        func read(_ count: Int) throws -> Data {
            guard position + UInt64(count) <= fileSize else { throw incomplete }
            guard let data = try handle.read(upToCount: count), data.count == count else { throw incomplete }
            position += UInt64(count)
            return data
        }

        /// True right after reading a record header that started exactly where the trailer starts.
        var isInsideTrailer: Bool { position == bodyEnd + UInt64(recordHeaderSize) }

        var fractionRead: Double { min(1, Double(position) / Double(max(fileSize, 1))) }

        func close() { try? handle.close() }
    }

    // MARK: Helpers

    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(truncatingIfNeeded: crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(data.count))) }
    }

    /// CRC of a chunk's bytes, seeded with its position, so a chunk moved to another place is noticed too.
    static func chunkChecksum(index: UInt64, raw: UnsafePointer<UInt8>, length: Int) -> UInt32 {
        var position = index.littleEndian
        let seed = withUnsafeBytes(of: &position) { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, 8) }
        return UInt32(truncatingIfNeeded: crc32(seed, raw, uInt(length)))
    }

    /// The POSIX error number behind an error from Foundation or a system call, if there is one.
    static func posixCode(of error: Error) -> Int32 {
        var current: NSError? = error as NSError
        while let e = current {
            if e.domain == NSPOSIXErrorDomain { return Int32(e.code) }
            if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError { return ENOSPC }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return 0
    }

    private static func posixError() -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func le<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}

private extension Data {
    /// Little-endian integer at `offset` (relative to the start of this data).
    func le<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        _ = Swift.withUnsafeMutableBytes(of: &value) { target in
            copyBytes(to: target, from: (startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size))
        }
        return T(littleEndian: value)
    }
}
