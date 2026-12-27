import Foundation
import Testing
@testable import CodaCore

@Suite("Audio source transient retry tests")
struct AudioSourceRetryTests {
    @Test func retriesOnlyTransientHTTPStatuses() {
        for status in [408, 429, 500, 502, 503, 504] {
            #expect(AudioSourceRetryPolicy.shouldRetry(status: status))
        }
        for status in [200, 400, 403, 404, 410, 451] {
            #expect(!AudioSourceRetryPolicy.shouldRetry(status: status))
        }
    }

    @Test func retriesOnlyTransientTransportErrors() {
        #expect(AudioSourceRetryPolicy.shouldRetry(error: URLError(.timedOut)))
        #expect(AudioSourceRetryPolicy.shouldRetry(error: URLError(.networkConnectionLost)))
        #expect(AudioSourceRetryPolicy.shouldRetry(error: URLError(.cannotConnectToHost)))
        #expect(!AudioSourceRetryPolicy.shouldRetry(error: URLError(.cancelled)))
        #expect(!AudioSourceRetryPolicy.shouldRetry(error: URLError(.badURL)))
    }

    /// A bare HEAD often gets 403 from CDNs that require playback Referer or
    /// Cookie headers; only definite 404/410 should discard a valid stream.
    @Test func headProbeOnlyRejectsDefinitelyDeadLinks() {
        #expect(UnblockResolver.isDefinitelyDeadProbeStatus(404))
        #expect(UnblockResolver.isDefinitelyDeadProbeStatus(410))
        for status in [200, 206, 403, 405, 501, 503] {
            #expect(!UnblockResolver.isDefinitelyDeadProbeStatus(status))
        }
    }
}
