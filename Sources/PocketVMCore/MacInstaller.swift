import Foundation
import Virtualization

/// Downloads macOS restore images and installs them into new VMs.
@MainActor
public enum MacInstaller {
    /// Downloads the newest macOS this Mac supports into `dir` (normally ~/Downloads).
    /// Reuses the file if it is already there. A cancelled or failed download leaves no partial file.
    public static func downloadLatest(into dir: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let image: VZMacOSRestoreImage
        do {
            image = try await withCheckedThrowingContinuation { c in
                VZMacOSRestoreImage.fetchLatestSupported { c.resume(with: $0) }
            }
        } catch {
            throw PocketVMError.downloadFailed(error.localizedDescription)
        }
        try Task.checkCancellation()
        let destination = dir.appending(path: image.url.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            progress(1)
            return destination
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Check up front, so nobody downloads 15 GB only to be told there's no room to install it.
        try HostInfo.ensureFreeSpace(neededGB: HostInfo.requiredFreeGBForMacDownload,
                                     freeGB: HostInfo.freeDiskGB(at: dir))
        let temporary: URL
        do {
            temporary = try await Downloader.download(image.url, progress: progress)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PocketVMError.downloadFailed(error.localizedDescription)
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    /// Creates a new macOS VM and installs macOS from `ipsw`. On failure nothing is left behind.
    public static func install(ipsw: URL, library: VMLibrary, name: String, cpu: Int, memoryGB: Int, diskGB: Int,
                               progress: @escaping @MainActor (Double) -> Void) async throws -> VMConfig {
        let image: VZMacOSRestoreImage = try await withCheckedThrowingContinuation { c in
            VZMacOSRestoreImage.load(from: ipsw) { c.resume(with: $0) }
        }
        guard let requirements = image.mostFeaturefulSupportedConfiguration,
              requirements.hardwareModel.isSupported else {
            throw PocketVMError.unsupportedRestoreImage
        }
        let minMemoryGB = Int((requirements.minimumSupportedMemorySize + bytesPerGB - 1) / bytesPerGB)
        var config = library.newConfig(name: name,
                                       cpu: max(cpu, requirements.minimumSupportedCPUCount),
                                       memoryGB: max(memoryGB, minMemoryGB), diskGB: diskGB)
        let bundle = try library.prepareBundle(for: config, freeGB: nil)
        do {
            let model = requirements.hardwareModel
            try model.dataRepresentation.write(to: bundle.hardwareModelURL)
            try VZMacMachineIdentifier().dataRepresentation.write(to: bundle.machineIdentifierURL)
            _ = try VZMacAuxiliaryStorage(creatingStorageAt: bundle.auxiliaryStorageURL, hardwareModel: model, options: [])
            let configuration = try ConfigBuilder.build(bundle: bundle, config: config, macHardwareModel: model)
            try configuration.validate()
            let vm = VZVirtualMachine(configuration: configuration)
            let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: ipsw)
            let observation = installer.progress.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in
                let fraction = p.fractionCompleted
                Task { @MainActor in progress(fraction) }
            }
            defer { observation.invalidate() }
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                installer.install { c.resume(with: $0) }
            }
            config.installed = true
            try bundle.save(config)
            return config
        } catch {
            library.removeBundle(id: config.id)
            throw VMRunner.map(error)
        }
    }
}

/// Decides whether a failed download should resume where it stopped, start over, or give up.
enum DownloadRetry {
    enum Decision: Equatable {
        case resume(Data)
        case restart
        case giveUp
    }

    static let maxAttempts = 6

    private static let retryable: [URLError.Code] = [
        .networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost,
        .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
    ]

    static func decide(error: Error, attempt: Int) -> Decision {
        guard attempt < maxAttempts, let urlError = error as? URLError, retryable.contains(urlError.code) else {
            return .giveUp
        }
        if let data = urlError.downloadTaskResumeData { return .resume(data) }
        return .restart
    }

    /// Only failures in a row count toward the limit: an attempt that downloaded something resets the count.
    static func nextAttempt(after attempt: Int, madeProgress: Bool) -> Int {
        madeProgress ? 1 : attempt + 1
    }
}

/// URLSession download with progress, cancellation, and automatic resume after dropped connections.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var url: URL?
    private var failures = 0 // consecutive failures with no progress in between
    private var cancelled = false
    private let progress: @MainActor (Double) -> Void
    private var lastReported = -1.0
    private var bytesAtLastFailure: Int64 = 0
    private var bytesWritten: Int64 = 0

    private init(progress: @escaping @MainActor (Double) -> Void) {
        self.progress = progress
    }

    static func download(_ url: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let downloader = Downloader(progress: progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in downloader.begin(url, c) }
        } onCancel: {
            downloader.cancel()
        }
    }

    private func begin(_ url: URL, _ c: CheckedContinuation<URL, Error>) {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 24 * 60 * 60
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        lock.withLock {
            self.url = url
            self.session = session
            continuation = c
        }
        startTask(session.downloadTask(with: url))
    }

    private func startTask(_ newTask: URLSessionDownloadTask) {
        let wasCancelled = lock.withLock { () -> Bool in
            if !cancelled { task = newTask }
            return cancelled
        }
        if wasCancelled {
            newTask.cancel()
            finish(.failure(URLError(.cancelled)))
        } else {
            newTask.resume()
        }
    }

    private func cancel() {
        let current = lock.withLock { () -> URLSessionDownloadTask? in
            cancelled = true
            return task
        }
        current?.cancel()
    }

    private func finish(_ result: Result<URL, Error>) {
        let (c, session) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, URLSession?) in
            defer { continuation = nil; self.session = nil }
            return (continuation, self.session)
        }
        session?.finishTasksAndInvalidate()
        c?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.withLock { self.bytesWritten = totalBytesWritten }
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        guard abs(fraction - lastReported) >= 0.001 else { return }
        lastReported = fraction
        let report = progress
        Task { @MainActor in report(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        // The system deletes `location` when this method returns, so move it somewhere we own.
        let kept = FileManager.default.temporaryDirectory.appending(path: "PocketVM-\(UUID().uuidString).ipsw")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let failuresNow = lock.withLock { () -> Int in
            failures = DownloadRetry.nextAttempt(after: failures, madeProgress: bytesWritten > bytesAtLastFailure)
            bytesAtLastFailure = bytesWritten
            return failures
        }
        let decision = DownloadRetry.decide(error: error, attempt: failuresNow)
        guard decision != .giveUp, let url = lock.withLock({ self.url }) else {
            finish(.failure(error))
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Double(failuresNow) * 3) { [self] in
            switch decision {
            case let .resume(data): startTask(session.downloadTask(withResumeData: data))
            case .restart: lastReported = -1; startTask(session.downloadTask(with: url))
            case .giveUp: break
            }
        }
    }
}
