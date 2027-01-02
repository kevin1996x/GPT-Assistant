import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
private final class IPCheckNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
enum IPCheckFailure: Error, Equatable {
    case consentRequired, busy, throttled, serviceUnavailable, invalidResponse, cancelled
}

/// Scope one instance to the application lifetime. Only call from the
/// user-confirmed Check button. No automatic requests or retries.
actor IPCheckClient {
    private var running = false
    private var nextAttemptUptime: TimeInterval = 0
    func check(userConfirmed: Bool) async throws -> IPCheckResult {
        guard userConfirmed else { throw IPCheckFailure.consentRequired }
        guard !running else { throw IPCheckFailure.busy }
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime >= nextAttemptUptime else { throw IPCheckFailure.throttled }
        guard !Task.isCancelled else { throw IPCheckFailure.cancelled }
        running = true; nextAttemptUptime = uptime + 30
        defer { running = false }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 12; config.timeoutIntervalForResource = 15
        let session = URLSession(configuration:config,delegate:IPCheckNoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:IPCheckParser.endpoint)
        request.setValue("RemiMate/1.3 (manual IP check)",forHTTPHeaderField:"User-Agent")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        do {
            let (bytes,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse, http.url == IPCheckParser.endpoint else {throw IPCheckFailure.invalidResponse}
            if http.statusCode == 429 {
                let delay = Double(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 86400
                nextAttemptUptime = ProcessInfo.processInfo.systemUptime + min(86400,max(60,delay.isFinite ? delay : 86400))
                throw IPCheckFailure.throttled
            }
            guard http.statusCode == 200, http.expectedContentLength <= IPCheckParser.limit else { throw IPCheckFailure.serviceUnavailable }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < IPCheckParser.limit else {throw IPCheckFailure.invalidResponse}
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let parsed = IPCheckParser.parse(data), IPPublicAddress.isPublic(parsed.address) else {throw IPCheckFailure.invalidResponse}
            return parsed
        } catch let safe as IPCheckFailure { throw safe }
        catch is CancellationError { throw IPCheckFailure.cancelled }
        catch {
            // Do not surface raw transport errors or response body: they may contain IPs.
            if Task.isCancelled { throw IPCheckFailure.cancelled }
            throw IPCheckFailure.serviceUnavailable
        }
    }
}
