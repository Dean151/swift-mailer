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

import Testing
@testable import Mailer

private extension MailProvider {
    static let dummy = MailProvider(schemes: ["dummy"]) { dsn, _ in
        InMemoryTransport(name: dsn.host, error: dsn.host == "down" ? MailerError(.connectionFailed) : nil)
    }
}

@Suite("Mailer")
struct MailerTests {
    @Test("Tests can inspect what was sent")
    func outbox() async throws {
        let outbox = InMemoryTransport()
        try await Mailer(transport: outbox).send(.fixture())
        #expect(outbox.sent.first?.subject == "Facture")
        outbox.removeAll()
        #expect(outbox.sent.isEmpty)
    }

    @Test("A DSN builds nested transports with the given providers")
    func providers() async throws {
        let mailer = try Mailer(dsn: "failover(dummy://down roundrobin(dummy://up) null://null)", providers: [.dummy])
        #expect(mailer.transport.name == "failover(down roundrobin(up) null)")
        #expect(try await mailer.send(.fixture()).transport == "up")
    }

    @Test("An unknown scheme says what to import")
    func unknownScheme() {
        let error = #expect(throws: MailerDSNError.self) { try Mailer(dsn: "postmark+api://SECRET@default") }
        #expect(error?.reason.contains("MailerPostmark") == true)
        #expect(error?.reason.contains("SECRET") == false)
        #expect(throws: MailerDSNError.self) { try Mailer(dsn: "sendmail://default") }
    }

    @Test("Invalid messages never reach the transport", arguments: [
        Email.fixture(to: []), .fixture(to: ["not an address"]), .fixture(to: ["a@b.com\r\nBcc: c@d.com"]),
    ])
    func validation(email: Email) async {
        let outbox = InMemoryTransport()
        let error = await #expect(throws: MailerError.self) { try await Mailer(transport: outbox).send(email) }
        #expect(error?.isTransient == false)
        #expect(outbox.sent.isEmpty)
        guard case .invalidEmail = error?.kind else {
            Issue.record("Unexpected error: \(String(describing: error))")
            return
        }
    }

    @Test("Errors can be logged")
    func errorDescription() {
        let error = MailerError(
            .rejected, transport: "postmark+api", status: 422, providerCode: "406",
            providerMessage: "Inactive addresses: zoe@example.org,\r\nbob@example.org."
        )
        #expect("\(error)" == "MailerError.rejected from postmark+api (status 422, code 406): Inactive addresses: <redacted> <redacted>")
    }
}
