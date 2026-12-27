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

import Logging
import NIOConcurrencyHelpers

/// Sends through the first transport, and falls back to the next ones when
/// it fails.
///
/// After a failure that is not about the message itself (network, rate
/// limit, refused account…), a transport is set aside for `retryPeriod`, or
/// for ``MailerError/retryAfter`` when the provider gives a delay: it is then
/// tried only if all the others fail. Once the period is over, it takes its
/// place back.
///
/// - Important: After a timeout, there is no way to know if the message was
///   accepted. Falling back may then deliver it twice.
public struct FailoverTransport: MailTransport {
    private let group: TransportGroup

    /// - Precondition: `transports` is not empty.
    public init(
        _ transports: [any MailTransport],
        retryPeriod: Duration = .seconds(60),
        logger: Logger = .mailerDisabled
    ) {
        self.init(transports, retryPeriod: retryPeriod, logger: logger, now: { .now })
    }

    init(
        _ transports: [any MailTransport],
        retryPeriod: Duration,
        logger: Logger = .mailerDisabled,
        now: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        group = TransportGroup(keyword: "failover", transports, retryPeriod: retryPeriod, rotation: nil, logger: logger, now: now)
    }

    public var name: String { group.name }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try await group.send(email)
    }
}

/// Spreads messages over several transports, each taking its turn.
///
/// When a transport fails, the next ones are tried, with the same rules as
/// ``FailoverTransport``. The first transport used is random, so that
/// several short-lived processes still share the load.
public struct RoundRobinTransport: MailTransport {
    private let group: TransportGroup

    /// - Precondition: `transports` is not empty.
    public init(
        _ transports: [any MailTransport],
        retryPeriod: Duration = .seconds(60),
        logger: Logger = .mailerDisabled
    ) {
        self.init(
            transports,
            retryPeriod: retryPeriod,
            firstIndex: transports.indices.randomElement() ?? 0,
            logger: logger,
            now: { .now }
        )
    }

    init(
        _ transports: [any MailTransport],
        retryPeriod: Duration,
        firstIndex: Int,
        logger: Logger = .mailerDisabled,
        now: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        group = TransportGroup(keyword: "roundrobin", transports, retryPeriod: retryPeriod, rotation: firstIndex, logger: logger, now: now)
    }

    public var name: String { group.name }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try await group.send(email)
    }
}

/// The logic shared by both groups: only the order of attempts differs.
private final class TransportGroup: Sendable {
    private struct State {
        /// The transport whose turn it is, or `nil` to always start at 0.
        var rotation: Int?
        /// Until when each failing transport is set aside.
        var asideUntil: [Int: ContinuousClock.Instant] = [:]
    }

    let name: String
    private let transports: [any MailTransport]
    private let retryPeriod: Duration
    private let logger: Logger
    private let now: @Sendable () -> ContinuousClock.Instant
    private let state: NIOLockedValueBox<State>

    init(
        keyword: String,
        _ transports: [any MailTransport],
        retryPeriod: Duration,
        rotation: Int?,
        logger: Logger,
        now: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        precondition(!transports.isEmpty, "\(keyword) needs at least one transport")
        self.name = "\(keyword)(\(transports.map(\.name).joined(separator: " ")))"
        self.transports = transports
        self.retryPeriod = retryPeriod
        self.logger = logger
        self.now = now
        self.state = NIOLockedValueBox(State(rotation: rotation))
    }

    func send(_ email: Email) async throws(MailerError) -> SentMessage {
        var failures: [MailerError] = []
        for index in attemptOrder() {
            do {
                let transport = transports[index]
                let sent = try await withMailSpan("mail attempt", transport: transport.name) { () throws(MailerError) in
                    try await transport.send(email)
                }
                state.withLockedValue { $0.asideUntil[index] = nil }
                return sent
            } catch {
                if case .invalidEmail = error.kind {
                    throw error
                }
                // A cancelled task must not go on with the other transports.
                if Task.isCancelled || error.kind == .cancelled {
                    throw MailerError(.cancelled, transport: error.transport, underlyingError: error)
                }
                logger.notice("Mail transport failed", metadata: error.logMetadata)
                if error.concernsTransport {
                    let deadline = now().advanced(by: error.retryAfter ?? retryPeriod)
                    state.withLockedValue { $0.asideUntil[index] = deadline }
                }
                failures.append(error)
            }
        }
        throw MailerError(.allTransportsFailed, transport: name, failures: failures)
    }

    /// Healthy transports first, then the ones set aside as a last resort.
    private func attemptOrder() -> [Int] {
        let now = now()
        return state.withLockedValue { state in
            var order = Array(transports.indices)
            if let first = state.rotation {
                order = Array(order[first...] + order[..<first])
                state.rotation = (first + 1) % transports.count
            }
            let aside = state.asideUntil.filter { now < $0.value }
            return order.filter { aside[$0] == nil } + order.filter { aside[$0] != nil }
        }
    }
}
