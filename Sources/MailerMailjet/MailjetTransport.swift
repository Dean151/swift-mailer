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

import AsyncHTTPClient
import Foundation
import Mailer
import MailerHTTP
import SMTP

extension MailProvider {
    /// Handles `mailjet+api://KEY:SECRET@default`, and
    /// `mailjet://KEY:SECRET@default`, `mailjet+smtp://` and
    /// `mailjet+smtps://` which use Mailjet's SMTP server. With the API, add
    /// `?sandbox=true` to have messages checked but not delivered.
    public static var mailjet: MailProvider { mailjet(httpClient: .shared) }

    public static func mailjet(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["mailjet", "mailjet+api", "mailjet+smtp", "mailjet+smtps"]) { dsn, logger in
            let key = try dsn.requiredUser("an API key")
            let secret = try dsn.requiredPassword("a secret key")
            if dsn.scheme == "mailjet+api" {
                return MailjetTransport(
                    apiKey: key,
                    secretKey: secret,
                    sandbox: dsn.flag("sandbox", default: false),
                    endpoint: dsn.origin(defaultHost: "api.mailjet.com"),
                    httpClient: httpClient
                )
            }
            guard !dsn.flag("sandbox", default: false) else {
                throw MailerDSNError("The \"sandbox\" option needs the \"mailjet+api\" scheme.")
            }
            return try SMTPTransport(
                relay: dsn,
                configuration: SMTPConfiguration(
                    hostname: "in-v3.mailjet.com",
                    security: .startTLS,
                    credentials: .init(username: key, password: secret)
                ),
                logger: logger
            )
        }
    }
}

/// Sends messages through Mailjet's Send API (version 3.1).
///
/// The API accepts a single `Reply-To` address: messages with more fail with
/// `MailerError.Kind.unsupported`. The `date`, `messageID` and
/// `envelopeSender` of a message are ignored: Mailjet sets them itself.
///
/// Mailjet gives one identifier per recipient. `SentMessage.id` is the one
/// of the first `To` recipient.
public struct MailjetTransport: MailTransport {
    public let name = "mailjet+api"
    private let apiKey: String
    private let secretKey: String
    private let sandbox: Bool
    private let endpoint: String
    private let sender: HTTPSender

    /// - Parameter sandbox: When true, messages are checked by Mailjet but
    ///   not delivered.
    public init(
        apiKey: String,
        secretKey: String,
        sandbox: Bool = false,
        endpoint: String = "https://api.mailjet.com",
        httpClient: HTTPClient = .shared
    ) {
        self.init(apiKey: apiKey, secretKey: secretKey, sandbox: sandbox, endpoint: endpoint, sender: HTTPSender(client: httpClient))
    }

    package init(apiKey: String, secretKey: String, sandbox: Bool, endpoint: String, sender: HTTPSender) {
        self.apiKey = apiKey
        self.secretKey = secretKey
        self.sandbox = sandbox
        self.endpoint = endpoint
        self.sender = sender
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try email.validateForJSON(transport: name)
        guard email.replyTo.count <= 1 else {
            throw MailerError(.unsupported("The Mailjet API accepts a single Reply-To address."), transport: name)
        }
        let request = HTTPRequest(
            url: endpoint + "/v3.1/send",
            headers: [
                ("Accept", "application/json"),
                ("Authorization", "Basic " + Data("\(apiKey):\(secretKey)".utf8).base64EncodedString()),
                ("Content-Type", "application/json"),
            ],
            body: JSONPayload.encode(Payload(
                Messages: [Payload.Message(email, headers: try email.headerDictionary(transport: name))],
                SandboxMode: sandbox ? true : nil
            ))
        )
        let reply = try await sender.post(request, transport: name, failure: Self.failure)
        let message = reply.decoded(as: Reply.self)?.Messages?.first
        // A refused message can come with a successful HTTP status.
        if message?.Status == "error" {
            throw HTTPSender.error(for: Self.failure(reply), status: reply.status, transport: name)
        }
        return SentMessage(transport: name, id: message?.To?.first?.MessageID.map { String($0) })
    }

    private static func failure(_ reply: HTTPReply) -> ProviderFailure {
        let body = reply.decoded(as: Reply.self)
        let message = body?.Messages?.first?.Errors?.first
        // The status of the message is more precise than the HTTP one.
        let verdict: ProviderFailure.Verdict? = switch message?.StatusCode ?? body?.StatusCode {
        case 401, 403: .account
        case 429, .some(500...): .transient
        default: nil
        }
        return ProviderFailure(
            code: message?.ErrorCode ?? body?.ErrorCode,
            message: message?.ErrorMessage ?? body?.ErrorMessage,
            verdict: verdict
        )
    }

    /// Either `Messages`, or the fields of a global error.
    private struct Reply: Decodable {
        struct Message: Decodable {
            struct Recipient: Decodable {
                var MessageID: Int64?
            }

            struct Failure: Decodable {
                var ErrorCode: String?
                var ErrorMessage: String?
                var StatusCode: Int?
            }

            var Status: String?
            var To: [Recipient]?
            var Errors: [Failure]?
        }

        var Messages: [Message]?
        var ErrorCode: String?
        var ErrorMessage: String?
        var StatusCode: Int?
    }

    /// Property names are the ones of the API.
    private struct Payload: Encodable {
        struct Contact: Encodable {
            var Email: String
            var Name: String?

            init(_ mailbox: Mailbox) {
                Email = mailbox.address
                Name = mailbox.nonEmptyName
            }
        }

        struct Attachment: Encodable {
            var Filename: String
            var ContentType: String
            var Base64Content: Data
            var ContentID: String?

            init(_ attachment: Email.Attachment) {
                Filename = attachment.filename.singleLine
                ContentType = attachment.contentType
                Base64Content = Data(attachment.data)
                ContentID = attachment.contentID
            }
        }

        struct Message: Encodable {
            var From: Contact
            var To: [Contact]
            var Cc: [Contact]?
            var Bcc: [Contact]?
            var ReplyTo: Contact?
            var Subject: String
            var TextPart: String?
            var HTMLPart: String?
            var Headers: [String: String]?
            var Attachments: [Attachment]?
            var InlinedAttachments: [Attachment]?

            init(_ email: Email, headers: [String: String]?) {
                func list(_ mailboxes: [Mailbox]) -> [Contact]? {
                    mailboxes.isEmpty ? nil : mailboxes.map(Contact.init)
                }
                func list(_ attachments: [Email.Attachment]) -> [Attachment]? {
                    attachments.isEmpty ? nil : attachments.map(Attachment.init)
                }
                From = Contact(email.from)
                To = email.to.map(Contact.init)
                Cc = list(email.cc)
                Bcc = list(email.bcc)
                ReplyTo = email.replyTo.first.map(Contact.init)
                Subject = email.subject.singleLine
                TextPart = email.textBody
                HTMLPart = email.htmlBody
                Headers = headers
                Attachments = list(email.attachments.filter { $0.disposition == .attachment })
                InlinedAttachments = list(email.attachments.filter { $0.disposition != .attachment })
            }
        }

        var Messages: [Message]
        var SandboxMode: Bool?
    }
}
