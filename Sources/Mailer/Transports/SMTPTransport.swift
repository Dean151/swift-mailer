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
import NIOSSL
import SMTP

/// Sends messages through an SMTP server, with the `SMTPClient` of swift-smtp.
public struct SMTPTransport: MailTransport {
    public let name: String
    let client: SMTPClient
    /// Headers a provider needs on its SMTP relay. They do not replace the
    /// ones already in the message.
    let providerHeaders: [Email.Header]

    public init(client: SMTPClient, name: String = "smtp") {
        self.init(client: client, name: name, providerHeaders: [])
    }

    private init(client: SMTPClient, name: String, providerHeaders: [Email.Header]) {
        self.client = client
        self.name = name
        self.providerHeaders = providerHeaders
    }

    /// The SMTP relay of a provider, such as `postmark+smtp://`.
    package init(
        relay dsn: TransportDSN,
        configuration: SMTPConfiguration,
        providerHeaders: [Email.Header] = [],
        logger: Logger
    ) throws(MailerDSNError) {
        do {
            let client = try SMTPClient(configuration: configuration, logger: logger)
            self.init(client: client, name: dsn.scheme, providerHeaders: providerHeaders)
        } catch {
            throw MailerDSNError("The TLS configuration is invalid.")
        }
    }

    init(dsn: TransportDSN, logger: Logger) throws(MailerDSNError) {
        try self.init(relay: dsn, configuration: Self.configuration(for: dsn), logger: logger)
    }

    /// Applies the rules of <doc:DSNFormat>. Never falls back to plain text
    /// silently when a remote server does not offer `STARTTLS`.
    static func configuration(for dsn: TransportDSN) throws(MailerDSNError) -> SMTPConfiguration {
        for option in ["peer_fingerprint", "source_ip", "max_per_second"] where dsn.options[option] != nil {
            throw MailerDSNError("The \"\(option)\" option is not supported.")
        }

        let isLoopback = ["localhost", "127.0.0.1", "::1"].contains(dsn.host)
        let requiresTLS = dsn.flag("require_tls", default: false)
        let security: SMTPConfiguration.Security = if dsn.scheme == "smtps" {
            .tls
        } else if !dsn.flag("auto_tls", default: true) {
            .unencrypted
        } else if dsn.port == 465 || (dsn.port == nil && !isLoopback) {
            .tls
        } else if isLoopback && !requiresTLS {
            // Local relays and mail catchers rarely offer STARTTLS.
            .unencrypted
        } else {
            .startTLS
        }
        guard !(requiresTLS && security == .unencrypted) else {
            throw MailerDSNError("\"require_tls\" and \"auto_tls=false\" contradict each other.")
        }

        var configuration = SMTPConfiguration(
            hostname: dsn.host,
            port: dsn.port,
            security: security,
            credentials: dsn.user.map { .init(username: $0, password: dsn.password ?? "") }
        )
        if let localDomain = dsn.options["local_domain"], !localDomain.isEmpty {
            configuration.heloName = localDomain
        }
        if !dsn.flag("verify_peer", default: true) {
            configuration.tlsConfiguration.certificateVerification = .none
        }
        return configuration
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        var email = email
        for header in providerHeaders
        where !email.additionalHeaders.contains(where: { $0.name.lowercased() == header.name.lowercased() }) {
            email.additionalHeaders.append(header)
        }
        do {
            try await client.send(email)
        } catch {
            throw Self.map(error, transport: name)
        }
        return SentMessage(transport: name, id: email.messageID)
    }

    static func map(_ error: SMTPError, transport: String) -> MailerError {
        let kind: MailerError.Kind = switch error.kind {
        case let .invalidEmail(reason):
            .invalidEmail(reason)
        case .connectionFailed, .connectionClosed, .malformedReply:
            .connectionFailed
        case .timeout:
            .timeout
        case .startTLSUnavailable, .authenticationUnavailable:
            .accountRejected
        case .rejected:
            error.stage == .authentication && !error.isTransient ? .accountRejected : .rejected
        }
        let message = error.kind == .startTLSUnavailable
            ? "The server does not offer STARTTLS. To allow plain text, add \"auto_tls=false\" to the DSN."
            : error.reply?.lines.joined(separator: " ")
        return MailerError(
            kind,
            isTransient: error.isTransient,
            transport: transport,
            status: error.reply?.code,
            providerMessage: message,
            underlyingError: error
        )
    }
}
