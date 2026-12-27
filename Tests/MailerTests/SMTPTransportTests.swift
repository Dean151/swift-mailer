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

import SMTP
import Testing
@testable import Mailer

@Suite("SMTP transport")
struct SMTPTransportTests {
    @Test("The scheme, port and options choose the security", arguments: [
        ("smtp://example.com", SMTPConfiguration.Security.tls, 465),
        ("smtp://example.com:465", .tls, 465),
        ("smtps://example.com:587", .tls, 587),
        ("smtp://example.com:587", .startTLS, 587),
        ("smtp://example.com?auto_tls=false", .unencrypted, 25),
        ("smtp://mailpit:1025?auto_tls=0", .unencrypted, 1025),
        ("smtp://localhost", .unencrypted, 25),
        ("smtp://localhost:1025", .unencrypted, 1025),
        ("smtp://localhost:1025?require_tls=1", .startTLS, 1025),
        ("smtps://localhost", .tls, 465),
    ])
    func security(string: String, security: SMTPConfiguration.Security, port: Int) throws {
        let configuration = try SMTPTransport.configuration(for: TransportDSN(parsing: string))
        #expect(configuration.security == security)
        #expect(configuration.port == port)
    }

    @Test("Credentials and options are applied")
    func options() throws {
        let dsn = try TransportDSN(parsing: "smtp://a%40b.com:p%2Fw@example.com?local_domain=app.example.com&verify_peer=0")
        let configuration = try SMTPTransport.configuration(for: dsn)
        #expect(configuration.credentials?.username == "a@b.com")
        #expect(configuration.credentials?.password == "p/w")
        #expect(configuration.heloName == "app.example.com")
        #expect(configuration.tlsConfiguration.certificateVerification == .none)
    }

    @Test("The certificate is verified by default")
    func verification() throws {
        let configuration = try SMTPTransport.configuration(for: TransportDSN(parsing: "smtp://example.com"))
        #expect(configuration.tlsConfiguration.certificateVerification == .fullVerification)
        #expect(configuration.credentials == nil)
    }

    @Test("Options that cannot be honoured are refused", arguments: [
        "peer_fingerprint=abc", "source_ip=1.2.3.4", "max_per_second=2", "require_tls=1&auto_tls=0",
    ])
    func unsupported(options: String) {
        #expect(throws: MailerDSNError.self) {
            try SMTPTransport.configuration(for: TransportDSN(parsing: "smtp://example.com?\(options)"))
        }
    }

    @Test("SMTP errors keep their transience", arguments: [
        (SMTPError(.timeout), MailerError.Kind.timeout, true),
        (SMTPError(.connectionClosed), .connectionFailed, true),
        (SMTPError(.rejected, stage: .recipient, reply: SMTPReply(code: 451, lines: ["Later"])), .rejected, true),
        (SMTPError(.rejected, stage: .recipient, reply: SMTPReply(code: 550, lines: ["No"])), .rejected, false),
        (SMTPError(.rejected, stage: .authentication, reply: SMTPReply(code: 535, lines: ["Bad"])), .accountRejected, false),
        (SMTPError(.rejected, stage: .authentication, reply: SMTPReply(code: 454, lines: ["Later"])), .rejected, true),
        (SMTPError(.startTLSUnavailable), .accountRejected, false),
    ])
    func mapping(error: SMTPError, kind: MailerError.Kind, isTransient: Bool) {
        let mapped = SMTPTransport.map(error, transport: "smtp")
        #expect(mapped.kind == kind)
        #expect(mapped.isTransient == isTransient)
        #expect(mapped.isTransient == error.isTransient)
        #expect(mapped.status == error.reply?.code)
    }

    @Test("An unreachable server is a transient connection failure", .timeLimit(.minutes(1)))
    func unreachable() async throws {
        // Port 1 of the loopback refuses connections at once.
        let mailer = try Mailer(dsn: "smtp://localhost:1")
        let error = await #expect(throws: MailerError.self) { try await mailer.send(.fixture()) }
        #expect(error?.kind == .connectionFailed)
        #expect(error?.isTransient == true)
        #expect(error?.transport == "smtp")
    }
}
