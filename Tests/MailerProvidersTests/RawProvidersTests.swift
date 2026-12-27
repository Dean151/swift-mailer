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

import Foundation
import Mailer
import MailerHTTP
import MailerMailgun
import Testing
@testable import MailerSES

@Suite("Mailgun")
struct MailgunTransportTests {
    private func transport(_ stub: HTTPStub) -> MailgunTransport {
        MailgunTransport(apiKey: "KEY", domain: "mg.example.com", endpoint: "https://mg.test", name: "mailgun", sender: stub.sender)
    }

    @Test("The message is uploaded as MIME, Bcc only in the recipients")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"id":"<id-1>","message":"Queued"}"#)
        #expect(try await transport(stub).send(.full).id == "<id-1>")

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://mg.test/v3/mg.example.com/messages.mime")
        #expect(request.header("Authorization") == "Basic YXBpOktFWQ==")
        let boundary = try #require(request.header("Content-Type")?.split(separator: "boundary=").last)
        let parts = request.text.components(separatedBy: "--\(boundary)")
        try #require(parts.count == 4)
        #expect(parts[0].isEmpty)
        #expect(parts[1] == "\r\nContent-Disposition: form-data; name=\"to\"\r\n\r\nzoe@example.org,bob@example.org,cc@example.org,bcc@example.org\r\n")
        #expect(parts[2].contains("name=\"message\"; filename=\"message.mime\""))
        #expect(parts[2].contains("Subject: "))
        #expect(parts[2].contains("bcc@example.org") == false)
        #expect(parts[3] == "--\r\n")
    }

    @Test("Failures are classified", arguments: [
        (400, MailerError.Kind.rejected, false), (401, .accountRejected, false),
        (429, .rejected, true), (500, .rejected, true),
    ])
    func failures(status: Int, kind: MailerError.Kind, isTransient: Bool) async {
        // Mailgun answers 401 with plain text.
        let stub = HTTPStub(status: status, body: status == 401 ? "Forbidden" : #"{"message":"No"}"#)
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerMessage == (status == 401 ? nil : "No"))
    }
}

@Suite("SES")
struct SESTransportTests {
    private func transport(_ stub: HTTPStub, token: String? = nil) -> SESTransport {
        SESTransport(
            credentials: .init(accessKeyID: "AKID", secretAccessKey: "SECRET", sessionToken: token),
            region: "eu-west-3", endpoint: "https://ses.test", name: "ses", sender: stub.sender,
            now: { Date(timeIntervalSince1970: 1_440_938_160) }
        )
    }

    private struct Payload: Decodable {
        struct Destination: Decodable { var ToAddresses: [String] }
        struct Content: Decodable {
            struct Raw: Decodable {
                var data: Data
                enum CodingKeys: String, CodingKey { case data = "Data" }
            }
            var Raw: Raw
        }
        var Destination: Destination
        var Content: Content
        var FeedbackForwardingEmailAddress: String?
    }

    @Test("The message is sent as raw MIME, Bcc only in the destination")
    func payload() async throws {
        let stub = HTTPStub(body: #"{"MessageId":"id-1"}"#)
        var email = Email.full
        email.envelopeSender = "bounces@example.com"
        #expect(try await transport(stub, token: "TOKEN").send(email).id == "id-1")

        let request = try #require(stub.requests.first)
        #expect(request.url == "https://ses.test/v2/email/outbound-emails")
        #expect(request.header("X-Amz-Date") == "20150830T123600Z")
        #expect(request.header("X-Amz-Security-Token") == "TOKEN")
        #expect(request.header("Authorization")?.hasPrefix(
            "AWS4-HMAC-SHA256 Credential=AKID/20150830/eu-west-3/ses/aws4_request, SignedHeaders=content-type;host;x-amz-date;x-amz-security-token, Signature="
        ) == true)

        let payload = try JSONDecoder().decode(Payload.self, from: Data(request.body))
        #expect(payload.Destination.ToAddresses == ["zoe@example.org", "bob@example.org", "cc@example.org", "bcc@example.org"])
        #expect(payload.FeedbackForwardingEmailAddress == "bounces@example.com")
        let message = String(decoding: payload.Content.Raw.data, as: UTF8.self)
        #expect(message.contains("MIME-Version: 1.0\r\n"))
        #expect(message.contains("bcc@example.org") == false)
    }

    @Test("The signature matches AWS's get-vanilla test vector")
    func signature() {
        let signature = AWSSignature(
            credentials: .init(accessKeyID: "AKIDEXAMPLE", secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            region: "us-east-1", service: "service", date: Date(timeIntervalSince1970: 1_440_938_160)
        )
        let headers = signature.headers(method: "GET", host: "example.amazonaws.com", path: "/", headers: [], body: [])
        #expect(headers.last?.value == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
    }

    @Test("Failures are classified", arguments: [
        (400, "MessageRejected", MailerError.Kind.rejected, false),
        (400, "SendingPausedException", .accountRejected, false),
        (400, "LimitExceededException", .rejected, true),
        (403, "SignatureDoesNotMatch", .accountRejected, false),
        (429, "TooManyRequestsException", .rejected, true),
    ])
    func failures(status: Int, code: String, kind: MailerError.Kind, isTransient: Bool) async {
        let stub = HTTPStub(
            status: status, headers: [("x-amzn-errortype", "\(code):http://internal.amazon.com/")], body: #"{"message":"No"}"#
        )
        let error = await #expect(throws: MailerError.self) { try await transport(stub).send(.simple) }
        #expect(error?.kind == kind)
        #expect(error?.isTransient == isTransient)
        #expect(error?.providerCode == code)
        #expect(error?.providerMessage == "No")
    }

    @Test("Credentials come from the DSN, then from the environment")
    func credentials() throws {
        let environment = ["AWS_ACCESS_KEY_ID": "ENV", "AWS_SECRET_ACCESS_KEY": "S", "AWS_SESSION_TOKEN": "T"]
        let explicit = try MailProvider.credentials(for: TransportDSN(parsing: "ses://ID:a%2Fb@default"), environment: environment)
        #expect(explicit.accessKeyID == "ID")
        #expect(explicit.secretAccessKey == "a/b")
        #expect(explicit.sessionToken == nil)
        let ambient = try MailProvider.credentials(for: TransportDSN(parsing: "ses://default"), environment: environment)
        #expect(ambient.accessKeyID == "ENV")
        #expect(ambient.sessionToken == "T")
        #expect(throws: MailerDSNError.self) {
            try MailProvider.credentials(for: TransportDSN(parsing: "ses://default"), environment: [:])
        }
    }
}
