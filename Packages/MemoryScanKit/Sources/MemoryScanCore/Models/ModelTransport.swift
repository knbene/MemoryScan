import Foundation
import Synchronization

public enum ModelError: Error, Sendable, Equatable {
    case offline
    case http(Int)
    case untrustedHost(String)
    case sizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch
    case notInstalled(ModelRole)
    case corrupt(ModelRole)
    case cancelled
    case insufficientSpace
    case io(String)
}

/// Lädt eine Datei an einen vorgegebenen Ort. Tests ersetzen dieses Protokoll.
public protocol ModelTransport: Sendable {
    func download(_ url: URL, to destination: URL, maximumBytes: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws(ModelError)
}

/// Der einzige Netzwerkzugriff der Anwendung. Er lädt nur per HTTPS von fest hinterlegten GitHub-Hosts,
/// sendet weder Cookies noch Kennungen und speichert keinen Cache.
public struct HTTPSModelTransport: ModelTransport {
    static let trustedHosts: Set<String> = ["media.githubusercontent.com"]

    public init() {}

    public func download(_ url: URL, to destination: URL, maximumBytes: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws(ModelError) {
        guard Self.isTrusted(url) else { throw .untrustedHost(url.host() ?? "") }
        let delegate = DownloadDelegate(destination: destination, maximumBytes: maximumBytes, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "MemoryScan"]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        let result: Result<Void, ModelError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        try result.get()
    }

    static func isTrusted(_ url: URL) -> Bool {
        url.scheme == "https" && trustedHosts.contains(url.host()?.lowercased() ?? "")
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private struct State {
        var continuation: CheckedContinuation<Result<Void, ModelError>, Never>?
        var failure: ModelError?
    }

    private let state = Mutex(State())
    private let destination: URL
    private let maximumBytes: Int64
    private let progress: @Sendable (Int64) -> Void

    init(destination: URL, maximumBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.maximumBytes = maximumBytes
        self.progress = progress
    }

    func start(_ continuation: CheckedContinuation<Result<Void, ModelError>, Never>) {
        state.withLock { $0.continuation = continuation }
    }

    private func fail(_ error: ModelError) {
        state.withLock { if $0.failure == nil { $0.failure = error } }
    }

    // Mit Completion Handler statt async: Swift 6.4.4 stürzt beim Übersetzen der async-Variante ab.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, HTTPSModelTransport.isTrusted(url) else {
            fail(.untrustedHost(request.url?.host() ?? ""))
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximumBytes {
            fail(.sizeMismatch(expected: maximumBytes, actual: totalBytesWritten))
            downloadTask.cancel()
        } else {
            progress(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return fail(.http(status)) }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            fail(.io(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let mapped: ModelError? = (error as? URLError).map { error in
            switch error.code {
            case .cancelled: .cancelled
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .timedOut, .dataNotAllowed: .offline
            default: .io(error.localizedDescription)
            }
        } ?? error.map { .io($0.localizedDescription) }
        let (continuation, failure) = state.withLock { state in
            defer { state.continuation = nil }
            return (state.continuation, state.failure ?? mapped)
        }
        continuation?.resume(returning: failure.map { .failure($0) } ?? .success(()))
    }
}
