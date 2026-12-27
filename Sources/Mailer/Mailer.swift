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

/// Sends `Email` messages through a transport chosen by a DSN.
///
/// ```swift
/// import Mailer
/// import MailerPostmark
///
/// let mailer = try Mailer(
///     dsn: "failover(postmark+api://KEY@default smtp://user:pass@smtp.example.com:465)",
///     providers: [.postmark]
/// )
/// try await mailer.send(email)
/// ```
///
/// A mailer can be shared freely across tasks. Create one and keep it:
/// `failover` and `roundrobin` remember which transports are failing.
///
/// Logs contain transport names and status codes only: never addresses,
/// content or credentials. The same goes for the spans: `mail send` for each
/// message, with a `mail attempt` child for each transport a group tries.
public struct Mailer: Sendable {
    public let transport: any MailTransport
    private let logger: Logger

    public init(transport: any MailTransport, logger: Logger = .mailerDisabled) {
        self.transport = transport
        self.logger = logger
    }

    /// - Parameters:
    ///   - dsn: The transport to use, as described in <doc:DSNFormat>.
    ///   - providers: The providers the DSN may use, in addition to
    ///     ``MailProvider/smtp`` and ``MailProvider/null``.
    /// - Throws: ``MailerDSNError``, or the error of a custom provider.
    public init(dsn: String, providers: [MailProvider] = [], logger: Logger = .mailerDisabled) throws {
        self.init(
            transport: try Self.transport(
                for: MailerDSN(parsing: dsn),
                providers: providers + [.smtp, .null],
                logger: logger
            ),
            logger: logger
        )
    }

    /// Validates the message, then hands it to the transport.
    ///
    /// - Throws: ``MailerError``. Check ``MailerError/isTransient`` to
    ///   decide whether to try again later.
    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        do {
            let sent = try await withMailSpan("mail send", transport: transport.name) { () throws(MailerError) in
                try email.validate()
                return try await transport.send(email)
            }
            logger.debug("Mail accepted", metadata: ["transport": "\(sent.transport)"])
            return sent
        } catch {
            logger.warning("Mail not sent", metadata: error.logMetadata)
            throw error
        }
    }

    private static func transport(
        for dsn: MailerDSN,
        providers: [MailProvider],
        logger: Logger
    ) throws -> any MailTransport {
        switch dsn {
        case let .failover(members, retryPeriod):
            return FailoverTransport(
                try members.map { try transport(for: $0, providers: providers, logger: logger) },
                retryPeriod: retryPeriod ?? .seconds(60),
                logger: logger
            )
        case let .roundRobin(members, retryPeriod):
            return RoundRobinTransport(
                try members.map { try transport(for: $0, providers: providers, logger: logger) },
                retryPeriod: retryPeriod ?? .seconds(60),
                logger: logger
            )
        case let .transport(dsn):
            guard let provider = providers.first(where: { $0.schemes.contains(dsn.scheme) }) else {
                throw unknownScheme(dsn.scheme)
            }
            return try provider.makeTransport(dsn, logger)
        }
    }

    private static func unknownScheme(_ scheme: String) -> MailerDSNError {
        let modules = [
            "ses": "MailerSES", "postmark": "MailerPostmark", "resend": "MailerResend",
            "mailgun": "MailerMailgun", "brevo": "MailerBrevo", "mailjet": "MailerMailjet",
            "sendgrid": "MailerSendGrid", "scaleway": "MailerScaleway",
        ]
        let family = String(scheme.prefix { $0 != "+" })
        guard let module = modules[family] else {
            return MailerDSNError("No provider handles the \"\(scheme)\" scheme.")
        }
        return MailerDSNError(
            "No provider handles the \"\(scheme)\" scheme. Import \(module) and pass \".\(family)\" in \"providers\"."
        )
    }
}

extension MailerError {
    var logMetadata: Logger.Metadata {
        [
            "transport": "\(transport ?? "-")",
            "error.kind": "\(kind)",
            "error.status": "\(status ?? 0)",
            "error.code": "\(providerCode ?? "-")",
            "error.transient": "\(isTransient)",
            "error.retry_after": "\(retryAfter.map { "\($0)" } ?? "-")",
        ]
    }
}

extension Logger {
    /// The default logger of the library, which discards everything.
    public static var mailerDisabled: Logger {
        Logger(label: "swift-mailer", factory: { _ in SwiftLogNoOpLogHandler() })
    }
}
