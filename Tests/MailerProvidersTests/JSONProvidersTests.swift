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
import MailerBrevo
import MailerHTTP
import MailerPostmark
import MailerResend
import Testing

@Suite("Postmark")
struct PostmarkTransportTests {
    private func transport(_ stub: HTTPStub, stream: String? = nil) -> PostmarkTransport {
        PostmarkTransport(serverToken: "KEY", messageStream: stream, endpoint: "https://pm.test", sender: stub.sender)
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"ErrorCode":0,"Message":"OK","MessageID":"id-1"}"#)
        let sent = try await transport(stub, stream: "broadcast").send(.full)
        #expect(sent == SentMessage(transport: "postmark+api", id: "id-1"))

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://pm.test/email")
        #expect(request.header("X-Postmark-Server-Token") == "KEY")
        try expectJSON(request.body, equals: #"""
        {"From": "\"Example, Inc.\" <contact@example.com>",
         "To": "Zoé <zoe@example.org>, bob@example.org", "Cc": "cc@example.org", "Bcc": "bcc@example.org",
         "ReplyTo": "reply@example.com", "Subject": "Facture  Bcc: x",
         "TextBody": "Bonjour", "HtmlBody": "<p>Bonjour</p>", "MessageStream": "broadcast",
         "Headers": [{"Name": "X-Test", "Value": "é"}],
         "Attachments": [{"Name": "a.txt", "Content": "SGkh", "ContentType": "text/plain"}]}
        """#)
    }

    @Test("Inline images have a cid: prefix")
    func inline() async throws {
        let stub = HTTPStub()
        try await transport(stub).send(.inlineImage)
        #expect(stub.requests.first?.text.contains(#""ContentID":"cid:logo""#) == true)
    }

    @Test("Failures are classified", arguments: [
        (422, 406, MailerError.Kind.rejected, false),
        (422, 413, .accountRejected, false),
        (401, 10, .accountRejected, false),
        (429, 0, .rejected, true),
        (503, 100, .rejected, true),
    ])
    func failures(status: Int, code: Int, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(status: status, body: #"{"ErrorCode":\#(code),"Message":"Refused zoe@example.org"}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.status == status)
        #expect(error?.providerCode == "\(code)")
        #expect(error?.providerMessage == "Refused <redacted>")
    }

    @Test("A Bcc-only message is left to other transports")
    func bccOnly() async {
        let stub = HTTPStub()
        let email = Email(from: "a@example.com", bcc: ["b@example.com"], subject: "S", body: .text("T"))
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(email) }
        guard case .unsupported = error?.kind else {
            Issue.record("Unexpected error: \(String(describing: error))")
            return
        }
        #expect(stub.requests.isEmpty)
    }
}

@Suite("Resend")
struct ResendTransportTests {
    private func transport(_ stub: HTTPStub) -> ResendTransport {
        ResendTransport(apiKey: "KEY", endpoint: "https://resend.test", sender: stub.sender)
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"id":"id-1"}"#)
        var email = Email.full
        email.messageID = "m@example.com"
        #expect(try await transport(stub).send(email).id == "id-1")

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://resend.test/emails")
        #expect(request.header("Authorization") == "Bearer KEY")
        try expectJSON(request.body, equals: #"""
        {"from": "\"Example, Inc.\" <contact@example.com>",
         "to": ["Zoé <zoe@example.org>", "bob@example.org"], "cc": ["cc@example.org"], "bcc": ["bcc@example.org"],
         "reply_to": ["reply@example.com"], "subject": "Facture  Bcc: x",
         "text": "Bonjour", "html": "<p>Bonjour</p>",
         "headers": {"X-Test": "é", "Message-ID": "<m@example.com>"},
         "attachments": [{"filename": "a.txt", "content": "SGkh", "content_type": "text/plain"}]}
        """#)
    }

    @Test("Inline images have a content ID")
    func inline() async throws {
        let stub = HTTPStub()
        try await transport(stub).send(.inlineImage)
        #expect(stub.requests.first?.text.contains(#""content_id":"logo""#) == true)
    }

    @Test("Failures are classified", arguments: [
        (422, "missing_required_field", MailerError.Kind.rejected, false),
        (403, "suspended_api_key", .accountRejected, false),
        (429, "daily_quota_exceeded", .rejected, true),
        (500, "application_error", .rejected, true),
    ])
    func failures(status: Int, code: String, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(status: status, body: #"{"statusCode":\#(status),"name":"\#(code)","message":"No"}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerCode == code)
    }

    @Test("The same header twice is refused rather than dropped")
    func duplicateHeaders() async {
        let stub = HTTPStub()
        var email = Email.simple
        email.additionalHeaders = [.init("X-A", "1"), .init("x-a", "2")]
        await #expect(throws: MailerError.self) { try await transport(stub).send(email) }
        #expect(stub.requests.isEmpty)
    }
}

@Suite("Brevo")
struct BrevoTransportTests {
    private func transport(_ stub: HTTPStub) -> BrevoTransport {
        BrevoTransport(apiKey: "KEY", endpoint: "https://brevo.test", sender: stub.sender)
    }

    @Test("The payload follows the API")
    func payload() async throws {
        let stub = HTTPStub(status: 201, body: #"{"messageId":"<id-1@relay>"}"#)
        #expect(try await transport(stub).send(.full).id == "<id-1@relay>")

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://brevo.test/v3/smtp/email")
        #expect(request.header("api-key") == "KEY")
        try expectJSON(request.body, equals: #"""
        {"sender": {"email": "contact@example.com", "name": "Example, Inc."},
         "to": [{"email": "zoe@example.org", "name": "Zoé"}, {"email": "bob@example.org"}],
         "cc": [{"email": "cc@example.org"}], "bcc": [{"email": "bcc@example.org"}],
         "replyTo": {"email": "reply@example.com"}, "subject": "Facture  Bcc: x",
         "textContent": "Bonjour", "htmlContent": "<p>Bonjour</p>", "headers": {"X-Test": "é"},
         "attachment": [{"name": "a.txt", "content": "SGkh"}]}
        """#)
    }

    @Test("What the API cannot send is refused before any request")
    func unsupported() async {
        let stub = HTTPStub()
        var twoReplyTo = Email.simple
        twoReplyTo.replyTo = ["a@example.com", "b@example.com"]
        for email in [Email.inlineImage, twoReplyTo] {
            let error = await #expect(throws: MailerError.self) { try await transport(stub).send(email) }
            #expect(error?.isTransient == false)
        }
        #expect(stub.requests.isEmpty)
    }

    @Test("Failures are classified", arguments: [
        (400, "invalid_parameter", MailerError.Kind.rejected),
        (400, "not_enough_credits", .accountRejected),
        (401, "unauthorized", .accountRejected),
    ])
    func failures(status: Int, code: String, kind: MailerError.Kind) async {
        let stub = HTTPStub(status: status, body: #"{"code":"\#(code)","message":"No"}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == false)
        #expect(error?.providerCode == code)
    }
}
