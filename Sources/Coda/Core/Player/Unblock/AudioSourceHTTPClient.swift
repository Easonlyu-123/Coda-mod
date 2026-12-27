import Foundation
import os.log

enum AudioSourceError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
    case transport(URLError.Code)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid audio-source URL"
        case .invalidResponse: return "Invalid audio-source HTTP response"
        case .httpStatus(let status): return "Audio-source HTTP status \(status)"
        case .transport(let code): return "Audio-source network error \(code.rawValue)"
        }
    }
}

/// Whether a failed audio-source request is worth repeating once. Only
/// transient transport / gateway failures are retried; 403, 404 and bad
/// responses fail fast so the resolver can move on to the next source.
enum AudioSourceRetryPolicy {
    static func shouldRetry(status: Int) -> Bool {
        status == 408 || status == 429 || (500..<505).contains(status)
    }

    static func shouldRetry(error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .resourceUnavailable,
             .notConnectedToInternet, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }
}

struct AudioSourceClient {
    static let shared = AudioSourceClient()

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "audio-source")
    /// One attempt. A transient failure gets one short backoff retry, so a
    /// single request stays bounded while surviving a momentary 503 or timeout.
    static let requestTimeout: TimeInterval = 8
    static let retryBackoff: TimeInterval = 0.3
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: configuration)
    }

    func data(
        from urlString: String,
        source: AudioSourceID,
        operation: String,
        userAgent: String = "Mozilla/5.0"
    ) async throws -> Data {
        guard let url = URL(string: urlString) else { throw AudioSourceError.invalidURL }
        return try await data(from: url, source: source, operation: operation, userAgent: userAgent)
    }

    func data(
        from url: URL,
        source: AudioSourceID,
        operation: String,
        userAgent: String = "Mozilla/5.0"
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.requestTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return try await execute(request, source: source, operation: operation)
    }

    private func execute(
        _ request: URLRequest,
        source: AudioSourceID,
        operation: String
    ) async throws -> Data {
        let startedAt = Date()
        for attempt in 0...1 {
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(Self.retryBackoff * 1_000_000_000))
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    logFailure(source: source, operation: operation, url: request.url, detail: "non-http", startedAt: startedAt)
                    throw AudioSourceError.invalidResponse
                }
                let status = httpResponse.statusCode
                guard (200..<300).contains(status) else {
                    if attempt == 0 && AudioSourceRetryPolicy.shouldRetry(status: status) { continue }
                    logFailure(
                        source: source,
                        operation: operation,
                        url: request.url,
                        detail: "status=\(status)",
                        startedAt: startedAt
                    )
                    throw AudioSourceError.httpStatus(status)
                }
                return data
            } catch let error as AudioSourceError {
                throw error
            } catch let error as URLError {
                if attempt == 0 && AudioSourceRetryPolicy.shouldRetry(error: error) { continue }
                logFailure(
                    source: source,
                    operation: operation,
                    url: request.url,
                    detail: "url-error=\(error.code.rawValue)",
                    startedAt: startedAt
                )
                throw AudioSourceError.transport(error.code)
            } catch {
                logFailure(source: source, operation: operation, url: request.url, detail: "unexpected", startedAt: startedAt)
                throw error
            }
        }
        throw AudioSourceError.invalidResponse
    }

    private func logFailure(
        source: AudioSourceID,
        operation: String,
        url: URL?,
        detail: String,
        startedAt: Date
    ) {
        let elapsedMS = Int(Date().timeIntervalSince(startedAt) * 1_000)
        Self.log.error(
            "source=\(source.rawValue, privacy: .public) operation=\(operation, privacy: .public) host=\(url?.host ?? "", privacy: .public) detail=\(detail, privacy: .public) elapsed-ms=\(elapsedMS, privacy: .public)"
        )
    }
}
