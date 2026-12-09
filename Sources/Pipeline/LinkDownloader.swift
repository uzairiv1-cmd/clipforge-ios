import Foundation

enum DownloadError: LocalizedError {
    case http(Int)
    case webPage

    var errorDescription: String? {
        switch self {
        case .http(let code): return "The download failed (server answered \(code)). Check that the link is public."
        case .webPage: return "That link opens a web page, not a video file. Use the file's direct download link."
        }
    }
}

/// Downloads a video from a link into the app's temporary folder, reporting progress.
final class LinkDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var saved: URL?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    init(progress: @escaping @Sendable (Double, Int64) -> Void) {
        self.progress = progress
    }

    func download(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                continuation = cont
                let config = URLSessionConfiguration.default
                config.timeoutIntervalForRequest = 60
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = session
                var request = URLRequest(url: url)
                request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                self.task = task
                task.resume()
            }
        } onCancel: {
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : -1
        progress(fraction, totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is deleted when this method returns, so move it now.
        let response = downloadTask.response as? HTTPURLResponse
        if let code = response?.statusCode, !(200..<300).contains(code) {
            finish(.failure(DownloadError.http(code)))
            return
        }
        if let type = response?.mimeType?.lowercased(), type.hasPrefix("text/html") {
            finish(.failure(DownloadError.webPage))
            return
        }
        var ext = (response?.suggestedFilename.map { ($0 as NSString).pathExtension } ?? "").lowercased()
        if ext.isEmpty { ext = downloadTask.originalRequest?.url?.pathExtension.lowercased() ?? "" }
        if ext.isEmpty || ext.count > 5 { ext = "mp4" }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            saved = dest
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        } else if let saved {
            finish(.success(saved))
        } else {
            finish(.failure(DownloadError.webPage))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
    }

    /// Suggested project name from the link.
    static func name(for url: URL) -> String {
        let last = url.deletingPathExtension().lastPathComponent
        if last.isEmpty || last == "/" || last == "download" { return url.host ?? "Video from link" }
        return last.removingPercentEncoding ?? last
    }
}
