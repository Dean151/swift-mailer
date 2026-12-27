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

import MIME

/// An error raised while sending an `Email`, whatever the transport.
///
/// Errors never contain credentials. In provider messages, every word that
/// looks like an e-mail address is replaced by `<redacted>`, so the error
/// can be logged as is.
public struct MailerError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The message is invalid for every transport. The associated value
        /// explains why, without quoting any address.
        case invalidEmail(String)
        /// The message is valid, but uses a feature this transport lacks.
        /// Another transport may accept it.
        case unsupported(String)
        /// The connection failed, or was closed before an answer.
        case connectionFailed
        /// No answer in time. The message may have been accepted.
        case timeout
        /// The server or provider refused the message.
        case rejected
        /// The provider refused the account rather than the message: wrong
        /// key, suspended account, no credit left.
        case accountRejected
        /// The task was cancelled. The message may have been accepted.
        case cancelled
        /// Every transport of a group failed. See ``MailerError/failures``.
        case allTransportsFailed
    }

    public var kind: Kind
    /// Whether trying again later may succeed.
    ///
    /// Network failures, timeouts, rate limits and server errors are
    /// transient. Invalid messages, refused accounts and other rejections
    /// are permanent. When every transport of a group failed, the error is
    /// transient as soon as one of the failures is.
    public var isTransient: Bool
    /// How long to wait before trying again, when the provider says so.
    ///
    /// It comes from the `Retry-After` header of HTTP APIs, and is at most
    /// one day. When every transport of a group failed, it is the shortest
    /// delay of the transient failures, or `nil` if one of them has none.
    public var retryAfter: Duration?
    /// The name of the transport that failed, if the message reached one.
    public var transport: String?
    /// The HTTP status or the SMTP reply code.
    public var status: Int?
    /// The provider's own error code, such as `406` for Postmark or
    /// `MessageRejected` for SES.
    public var providerCode: String?
    /// The provider's explanation, with addresses redacted.
    public var providerMessage: String?
    /// With ``Kind/allTransportsFailed``, one error per transport, in the
    /// order they were tried.
    public var failures: [MailerError]
    /// The lower-level error (`SMTPError`, `HTTPClientError`…), if any.
    public var underlyingError: (any Error & Sendable)?

    /// - Parameter isTransient: `nil` uses the usual answer for `kind`:
    ///   `true` for connection failures, timeouts and cancellations.
    public init(
        _ kind: Kind,
        isTransient: Bool? = nil,
        retryAfter: Duration? = nil,
        transport: String? = nil,
        status: Int? = nil,
        providerCode: String? = nil,
        providerMessage: String? = nil,
        failures: [MailerError] = [],
        underlyingError: (any Error & Sendable)? = nil
    ) {
        self.kind = kind
        let usuallyTransient = switch kind {
        case .connectionFailed, .timeout, .cancelled: true
        case .allTransportsFailed: failures.contains(where: \.isTransient)
        case .invalidEmail, .unsupported, .rejected, .accountRejected: false
        }
        self.isTransient = isTransient ?? usuallyTransient
        let transientFailures = failures.filter(\.isTransient)
        let delays = transientFailures.compactMap(\.retryAfter)
        self.retryAfter = retryAfter ?? (delays.count == transientFailures.count ? delays.min() : nil)
        self.transport = transport
        self.status = status
        self.providerCode = providerCode
        self.providerMessage = providerMessage.map(Self.redacted)
        self.failures = failures
        self.underlyingError = underlyingError
    }

    /// Whether other messages would likely fail the same way, as opposed to
    /// a permanent refusal of this very message.
    var concernsTransport: Bool {
        switch kind {
        case .connectionFailed, .timeout, .accountRejected: true
        case .rejected: isTransient
        case .allTransportsFailed: failures.allSatisfy(\.concernsTransport)
        case .invalidEmail, .unsupported, .cancelled: false
        }
    }

    private static func redacted(_ message: String) -> String {
        message.prefix(500)
            .split(omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            .map { $0.contains("@") ? "<redacted>" : String($0) }
            .joined(separator: " ")
    }

    public var description: String {
        var description = "MailerError.\(kind)"
        if let transport {
            description += " from \(transport)"
        }
        let codes = [status.map { "status \($0)" }, providerCode.map { "code \($0)" }].compactMap { $0 }
        if !codes.isEmpty {
            description += " (\(codes.joined(separator: ", ")))"
        }
        if let providerMessage {
            description += ": \(providerMessage)"
        } else if let underlyingError {
            description += ": \(underlyingError)"
        } else if !failures.isEmpty {
            description += ": [\(failures.map(\.description).joined(separator: "; "))]"
        }
        return description
    }
}

extension Email {
    /// Checks everything `rendered()` checks, without encoding the content.
    package func validate() throws(MailerError) {
        guard !recipients.isEmpty else {
            throw MailerError(.invalidEmail("The message has no recipient."))
        }
        var probe = self
        probe.body = .text("")
        for index in probe.attachments.indices {
            probe.attachments[index].data = []
        }
        do {
            _ = try probe.rendered()
        } catch {
            throw MailerError(.invalidEmail(error.reason))
        }
    }
}
