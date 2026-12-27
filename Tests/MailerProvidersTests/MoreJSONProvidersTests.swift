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

import Mailer
import MailerHTTP
import MailerMailjet
import MailerScaleway
import MailerSendGrid
import Testing

@Suite("Mailjet")
struct MailjetTransportTests {
    private func transport(_ stub: HTTPStub, sandbox: Bool = false) -> MailjetTransport {
        MailjetTransport(apiKey: "KEY", secretKey: "SECRET", sandbox: sandbox, endpoint: "https://mj.test", sender: stub.sender)
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"Messages":[{"Status":"success","To":[{"Email":"zoe@example.org","MessageUUID":"u","MessageID":1152921511742440156}]}]}"#)
        let sent = try await transport(stub).send(.full)
        #expect(sent == SentMessage(transport: "mailjet+api", id: "1152921511742440156"))

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://mj.test/v3.1/send")
        #expect(request.header("Authorization") == "Basic S0VZOlNFQ1JFVA==")
        try expectJSON(request.body, equals: #"""
        {"Messages": [{
         "From": {"Email": "contact@example.com", "Name": "Example, Inc."},
         "To": [{"Email": "zoe@example.org", "Name": "Zoé"}, {"Email": "bob@example.org"}],
         "Cc": [{"Email": "cc@example.org"}], "Bcc": [{"Email": "bcc@example.org"}],
         "ReplyTo": {"Email": "reply@example.com"}, "Subject": "Facture  Bcc: x",
         "TextPart": "Bonjour", "HTMLPart": "<p>Bonjour</p>", "Headers": {"X-Test": "é"},
         "Attachments": [{"Filename": "a.txt", "ContentType": "text/plain", "Base64Content": "SGkh"}]}]}
        """#)
    }

    @Test("Inline images have their own list, and the sandbox can be enabled")
    func inline() async throws {
        let stub = HTTPStub()
        try await transport(stub, sandbox: true).send(.inlineImage)
        try expectJSON(try #require(stub.requests.first).body, equals: #"""
        {"SandboxMode": true, "Messages": [{
         "From": {"Email": "contact@example.com"}, "To": [{"Email": "zoe@example.org"}], "Subject": "S",
         "HTMLPart": "<img src=\"cid:logo\">",
         "InlinedAttachments": [{"Filename": "l.png", "ContentType": "image/png", "Base64Content": "AQ==", "ContentID": "logo"}]}]}
        """#)
    }

    @Test("A refused message is an error, whatever the HTTP status", arguments: [
        (200, 400, MailerError.Kind.rejected, false),
        (400, 400, .rejected, false),
        (400, 403, .accountRejected, false),
        (200, 500, .rejected, true),
    ])
    func messageErrors(status: Int, messageStatus: Int, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(
            status: status,
            body: #"{"Messages":[{"Status":"error","Errors":[{"ErrorCode":"mj-0013","StatusCode":\#(messageStatus),"ErrorMessage":"\"a@b\" is invalid"}]}]}"#
        )
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerCode == "mj-0013")
        #expect(error?.providerMessage == "<redacted> is invalid")
    }

    @Test("Global errors are classified", arguments: [
        (400, "mj-0002", MailerError.Kind.rejected, false),
        (401, "mj-0001", .accountRejected, false),
        (429, "mj-0000", .rejected, true),
    ])
    func globalErrors(status: Int, code: String, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(status: status, body: #"{"ErrorCode":"\#(code)","ErrorMessage":"No","StatusCode":\#(status)}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerCode == code)
    }

    @Test("Several Reply-To addresses are refused before any request")
    func replyTo() async {
        let stub = HTTPStub()
        var email = Email.simple
        email.replyTo = ["a@example.com", "b@example.com"]
        await #expect(throws: MailerError.self) { try await transport(stub).send(email) }
        #expect(stub.requests.isEmpty)
    }

    @Test("The sandbox is refused with SMTP, which would really send")
    func sandboxSMTP() {
        #expect(throws: MailerDSNError.self) {
            try Mailer(dsn: "mailjet://KEY:SECRET@default?sandbox=true", providers: [.mailjet])
        }
    }
}

@Suite("SendGrid")
struct SendGridTransportTests {
    private func transport(_ stub: HTTPStub) -> SendGridTransport {
        SendGridTransport(apiKey: "KEY", endpoint: "https://sg.test", sender: stub.sender)
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(status: 202, headers: [("X-Message-Id", "id-1")], body: "")
        var email = Email.full
        email.replyTo.append("other@example.com")
        email.messageID = "m@example.com"
        #expect(try await transport(stub).send(email) == SentMessage(transport: "sendgrid+api", id: "id-1"))

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://sg.test/v3/mail/send")
        #expect(request.header("Authorization") == "Bearer KEY")
        try expectJSON(request.body, equals: #"""
        {"personalizations": [{
          "to": [{"email": "zoe@example.org", "name": "Zoé"}, {"email": "bob@example.org"}],
          "cc": [{"email": "cc@example.org"}], "bcc": [{"email": "bcc@example.org"}]}],
         "from": {"email": "contact@example.com", "name": "Example, Inc."},
         "reply_to_list": [{"email": "reply@example.com"}, {"email": "other@example.com"}],
         "subject": "Facture  Bcc: x",
         "content": [{"type": "text/plain", "value": "Bonjour"}, {"type": "text/html", "value": "<p>Bonjour</p>"}],
         "headers": {"X-Test": "é", "Message-ID": "<m@example.com>"},
         "attachments": [{"filename": "a.txt", "type": "text/plain", "content": "SGkh", "disposition": "attachment"}]}
        """#)
    }

    @Test("Inline images have a content ID")
    func inline() async throws {
        let stub = HTTPStub(status: 202, body: "")
        try await transport(stub).send(.inlineImage)
        let text = try #require(stub.requests.first?.text)
        #expect(text.contains(#""content_id":"logo""#))
        #expect(text.contains(#""disposition":"inline""#))
    }

    @Test("The same recipient twice is refused before any request")
    func duplicates() async {
        let stub = HTTPStub()
        var email = Email.simple
        email.bcc = ["Zoe@example.org"]
        await #expect(throws: MailerError.self) { try await transport(stub).send(email) }
        #expect(stub.requests.isEmpty)
    }

    @Test("Failures are classified", arguments: [
        (400, MailerError.Kind.rejected, false), (401, .accountRejected, false),
        (403, .accountRejected, false), (429, .rejected, true), (500, .rejected, true),
    ])
    func failures(status: Int, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(status: status, body: #"{"errors":[{"message":"First.","field":null},{"message":"Second."}]}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerMessage == "First. Second.")
    }
}

@Suite("Scaleway")
struct ScalewayTransportTests {
    private func transport(_ stub: HTTPStub) -> ScalewayTransport {
        ScalewayTransport(
            projectID: "PROJECT", secretKey: "SECRET", region: "fr-par", endpoint: "https://scw.test",
            name: "scaleway", sender: stub.sender
        )
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"emails":[{"id":"x","message_id":"id-1"}]}"#)
        var email = Email.full
        email.replyTo = [Mailbox("reply@example.com", name: "Support"), Mailbox("zoe@example.com", name: "Zoé")]
        #expect(try await transport(stub).send(email) == SentMessage(transport: "scaleway", id: "id-1"))

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://scw.test/transactional-email/v1alpha1/regions/fr-par/emails")
        #expect(request.header("X-Auth-Token") == "SECRET")
        try expectJSON(request.body, equals: #"""
        {"project_id": "PROJECT", "from": {"email": "contact@example.com", "name": "Example, Inc."},
         "to": [{"email": "zoe@example.org", "name": "Zoé"}, {"email": "bob@example.org"}],
         "cc": [{"email": "cc@example.org"}], "bcc": [{"email": "bcc@example.org"}],
         "subject": "Facture  Bcc: x", "text": "Bonjour", "html": "<p>Bonjour</p>",
         "additional_headers": [{"key": "X-Test", "value": "é"},
          {"key": "Reply-To", "value": "Support <reply@example.com>, zoe@example.com"}],
         "attachments": [{"name": "a.txt", "type": "text/plain", "content": "SGkh"}]}
        """#)
    }

    @Test("Inline images are refused before any request")
    func inline() async {
        let stub = HTTPStub()
        await #expect(throws: MailerError.self) { try await transport(stub).send(.inlineImage) }
        #expect(stub.requests.isEmpty)
    }

    @Test("Failures are classified", arguments: [
        (400, "invalid_arguments", MailerError.Kind.rejected, false),
        (403, "permissions_denied", .accountRejected, false),
        (409, "transient_state", .rejected, true),
        (503, "", .rejected, true),
    ])
    func failures(status: Int, code: String, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(status: status, body: #"{"type":"\#(code)","message":"No"}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerCode == code)
    }
}
