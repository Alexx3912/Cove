import Foundation
import Testing
@testable import PocketVMCore

private func lost(resumeData: Data?) -> URLError {
    var info: [String: Any] = [:]
    if let resumeData { info[NSURLSessionDownloadTaskResumeData] = resumeData }
    return URLError(.networkConnectionLost, userInfo: info)
}

@Test func droppedConnectionWithResumeDataResumes() {
    let data = Data("resume".utf8)
    #expect(DownloadRetry.decide(error: lost(resumeData: data), attempt: 1) == .resume(data))
}

@Test func droppedConnectionWithoutResumeDataRestarts() {
    #expect(DownloadRetry.decide(error: lost(resumeData: nil), attempt: 1) == .restart)
    #expect(DownloadRetry.decide(error: URLError(.notConnectedToInternet), attempt: 2) == .restart)
    #expect(DownloadRetry.decide(error: URLError(.timedOut), attempt: 3) == .restart)
}

@Test func givesUpAfterMaxAttempts() {
    #expect(DownloadRetry.decide(error: lost(resumeData: Data("x".utf8)), attempt: DownloadRetry.maxAttempts) == .giveUp)
}

@Test func userCancelAndServerErrorsAreNotRetried() {
    #expect(DownloadRetry.decide(error: URLError(.cancelled), attempt: 1) == .giveUp)
    #expect(DownloadRetry.decide(error: URLError(.badServerResponse), attempt: 1) == .giveUp)
    #expect(DownloadRetry.decide(error: CocoaError(.fileWriteOutOfSpace), attempt: 1) == .giveUp)
}

@Test func downloadCancelledBeforeItStartsDoesNotRun() async throws {
    let file = tempDir().appending(path: "f.bin")
    try Data(count: 1_000_000).write(to: file)
    let task = Task { () -> URL in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await Downloader.download(file, progress: { _ in })
    }
    await #expect(throws: URLError.self) { _ = try await task.value }
}

@Test func macDownloadNeedsRoomForInstallerToo() {
    #expect(HostInfo.requiredFreeGBForMacDownload == 70)
}

@Test func retryCounterResetsWhenTheDownloadMadeProgress() {
    #expect(DownloadRetry.nextAttempt(after: 4, madeProgress: true) == 1)
    #expect(DownloadRetry.nextAttempt(after: 2, madeProgress: false) == 3)
}
