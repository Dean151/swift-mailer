//
//  MIT License
//
//  Copyright (c) 2026 Thomas Durand
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import NIOConcurrencyHelpers
import Testing
@testable import Mailer

private final class TestClock: Sendable {
    private let instant = NIOLockedValueBox(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLockedValue { $0 } }
    func advance(by duration: Duration) {
        instant.withLockedValue { $0 = $0.advanced(by: duration) }
    }
}

@Suite("Failover and round robin")
struct GroupTransportsTests {
    private let clock = TestClock()
    private let a = InMemoryTransport(name: "a")
    private let b = InMemoryTransport(name: "b")
    private let c = InMemoryTransport(name: "c")

    private func failover() -> FailoverTransport {
        FailoverTransport([a, b], retryPeriod: .seconds(60), now: { [clock] in clock.now })
    }

    private func roundRobin(from firstIndex: Int = 0) -> RoundRobinTransport {
        RoundRobinTransport([a, b, c], retryPeriod: .seconds(60), firstIndex: firstIndex, now: { [clock] in clock.now })
    }

    @Test("Failover uses the first transport while it works")
    func failoverOrder() async throws {
        let transport = failover()
        for _ in 0..<3 {
            #expect(try await transport.send(.fixture()).transport == "a")
        }
        #expect(b.sent.isEmpty)
        #expect(transport.name == "failover(a b)")
    }

    @Test("A failing transport is set aside, then takes its place back")
    func retryPeriod() async throws {
        let transport = failover()
        a.error = MailerError(.connectionFailed)
        #expect(try await transport.send(.fixture()).transport == "b")

        a.error = nil
        clock.advance(by: .seconds(59))
        #expect(try await transport.send(.fixture()).transport == "b")
        clock.advance(by: .seconds(1))
        #expect(try await transport.send(.fixture()).transport == "a")
    }

    @Test("The delay asked by the provider replaces the retry period", arguments: [Duration.seconds(5), .seconds(300)])
    func retryAfter(delay: Duration) async throws {
        let transport = failover()
        a.error = MailerError(.rejected, isTransient: true, retryAfter: delay)
        #expect(try await transport.send(.fixture()).transport == "b")

        a.error = nil
        clock.advance(by: delay - .seconds(1))
        #expect(try await transport.send(.fixture()).transport == "b")
        clock.advance(by: .seconds(1))
        #expect(try await transport.send(.fixture()).transport == "a")
    }

    @Test("When all fail, the delay is the shortest one, if all are known", arguments: [
        (MailerError(.timeout, retryAfter: .seconds(9)), MailerError(.timeout, retryAfter: .seconds(5)), Duration.seconds(5)),
        (MailerError(.timeout, retryAfter: .seconds(9)), MailerError(.accountRejected), .seconds(9)),
        (MailerError(.timeout, retryAfter: .seconds(9)), MailerError(.timeout), nil),
        (MailerError(.accountRejected), MailerError(.accountRejected), nil),
    ])
    func allFailDelay(first: MailerError, second: MailerError, expected: Duration?) async {
        a.error = first
        b.error = second
        let error = await #expect(throws: MailerError.self) { try await failover().send(.fixture()) }
        #expect(error?.retryAfter == expected)
    }

    @Test("A transport set aside is still the last resort")
    func lastResort() async throws {
        let transport = failover()
        a.error = MailerError(.timeout)
        try await transport.send(.fixture())
        a.error = nil
        b.error = MailerError(.timeout)
        #expect(try await transport.send(.fixture()).transport == "a")
    }

    @Test("Refusing one message does not set the transport aside", arguments: [
        MailerError.Kind.rejected, .unsupported("No inline images"),
    ])
    func messageRefused(kind: MailerError.Kind) async throws {
        let transport = failover()
        a.error = MailerError(kind)
        #expect(try await transport.send(.fixture()).transport == "b")
        a.error = nil
        #expect(try await transport.send(.fixture()).transport == "a")
    }

    @Test("When all fail, the error is transient if one failure is", arguments: [
        (MailerError(.timeout), MailerError(.timeout), true),
        (MailerError(.accountRejected), MailerError(.rejected, isTransient: true), true),
        (MailerError(.accountRejected), MailerError(.rejected), false),
    ])
    func allFail(first: MailerError, second: MailerError, isTransient: Bool) async {
        a.error = first
        b.error = second
        let error = await #expect(throws: MailerError.self) { try await failover().send(.fixture()) }
        #expect(error?.kind == .allTransportsFailed)
        #expect(error?.failures.map(\.kind) == [first.kind, second.kind])
        #expect(error?.isTransient == isTransient)
    }

    @Test("An invalid message is not tried elsewhere")
    func invalidEmail() async {
        a.error = MailerError(.invalidEmail("Nope"))
        let error = await #expect(throws: MailerError.self) { try await failover().send(.fixture()) }
        #expect(error?.kind == .invalidEmail("Nope"))
        #expect(b.sent.isEmpty)
    }

    @Test("A cancellation stops the failover")
    func cancellation() async {
        a.error = MailerError(.cancelled)
        let error = await #expect(throws: MailerError.self) { try await failover().send(.fixture()) }
        #expect(error?.kind == .cancelled)
        #expect(b.sent.isEmpty)
    }

    @Test("Round robin takes turns")
    func roundRobinOrder() async throws {
        let transport = roundRobin(from: 1)
        var used: [String] = []
        for _ in 0..<4 {
            used.append(try await transport.send(.fixture()).transport)
        }
        #expect(used == ["b", "c", "a", "b"])
    }

    @Test("Round robin skips failing transports")
    func roundRobinFailure() async throws {
        let transport = roundRobin()
        b.error = MailerError(.connectionFailed)
        var used: [String] = []
        for _ in 0..<4 {
            used.append(try await transport.send(.fixture()).transport)
        }
        #expect(used == ["a", "c", "c", "a"])
    }

    @Test("Concurrent sends are spread evenly")
    func concurrency() async throws {
        let transport = roundRobin()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<300 {
                group.addTask { try await transport.send(.fixture()) }
            }
            try await group.waitForAll()
        }
        #expect([a, b, c].map(\.sent.count) == [100, 100, 100])
    }
}
