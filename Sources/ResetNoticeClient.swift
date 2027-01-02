import Foundation
private final class ResetNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
enum ResetNoticeClient {
    enum Failure:Error {case limited}
    // Caller is responsible for explicit opt-in, schedule and cancel on disable/quit.
    static func fetch(now: Date = Date()) async throws -> ResetNoticeFeed? {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: ResetNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: ResetNoticeFeed.endpoint)
        req.setValue("RemiMate/1.3 (public reset notice)", forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        try Task.checkCancellation()
        let (bytes,response) = try await session.bytes(for:req)
        if (response as? HTTPURLResponse)?.statusCode == 429 {throw Failure.limited}
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == ResetNoticeFeed.endpoint,
              http.expectedContentLength <= ResetNoticeFeed.maxBytes else { return nil }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < ResetNoticeFeed.maxBytes else { return nil }
            data.append(byte)
        }
        return ResetNoticeFeed.parse(data,now:now)
    }
}
