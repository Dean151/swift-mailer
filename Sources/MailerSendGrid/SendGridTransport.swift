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
    /// Handles `sendgrid+api://KEY@default`, and `sendgrid://KEY@default`,
    /// `sendgrid+smtp://` and `sendgrid+smtps://` which use SendGrid's SMTP
    /// server. Add `?region=eu` for European subusers.
    public static var sendgrid: MailProvider { sendgrid(httpClient: .shared) }

    public static func sendgrid(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["sendgrid", "sendgrid+api", "sendgrid+smtp", "sendgrid+smtps"]) { dsn, logger in
            let key = try dsn.requiredUser("an API key")
            let region = dsn.options["region"].flatMap { $0.isEmpty || $0 == "global" ? nil : "\($0)." } ?? ""
            if dsn.scheme == "sendgrid+api" {
                return SendGridTransport(
                    apiKey: key,
                    endpoint: dsn.origin(defaultHost: "api.\(region)sendgrid.com"),
                    httpClient: httpClient
                )
            }
            return try SMTPTransport(
                relay: dsn,
                configuration: SMTPConfiguration(
                    hostname: "smtp.\(region)sendgrid.net",
                    // The user name is the same for everyone.
                    credentials: .init(username: "apikey", password: key)
                ),
                logger: logger
            )
        }
    }
}

/// Sends messages through SendGrid's Mail Send API (version 3).
///
/// The API refuses an address given twice among `to`, `cc` and `bcc`: such
/// messages fail with `MailerError.Kind.unsupported`. The `date` and
/// `envelopeSender` of a message are ignored: SendGrid sets them itself.
public struct SendGridTransport: MailTransport {
    public let name = "sendgrid+api"
    private let apiKey: String
    private let endpoint: String
    private let sender: HTTPSender

    /// - Parameter endpoint: Use `https://api.eu.sendgrid.com` for European
    ///   subusers.
    public init(
        apiKey: String,
        endpoint: String = "https://api.sendgrid.com",
        httpClient: HTTPClient = .shared
    ) {
        self.init(apiKey: apiKey, endpoint: endpoint, sender: HTTPSender(client: httpClient))
    }

    package init(apiKey: String, endpoint: String, sender: HTTPSender) {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.sender = sender
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try email.validateForJSON(transport: name)
        guard Set(email.recipients.map { $0.address.lowercased() }).count == email.recipients.count else {
            throw MailerError(.unsupported("The SendGrid API does not accept the same recipient twice."), transport: name)
        }
        var headers = try email.headerDictionary(transport: name) ?? [:]
        if let messageID = email.messageID {
            headers["Message-ID"] = "<\(messageID)>"
        }
        let request = HTTPRequest(
            url: endpoint + "/v3/mail/send",
            headers: [
                ("Authorization", "Bearer \(apiKey)"),
                ("Content-Type", "application/json"),
            ],
            body: JSONPayload.encode(Payload(email, headers: headers.isEmpty ? nil : headers))
        )
        let reply = try await sender.post(request, transport: name) { reply in
            let messages = reply.decoded(as: Failure.self)?.errors.compactMap(\.message) ?? []
            return ProviderFailure(message: messages.isEmpty ? nil : messages.joined(separator: " "))
        }
        return SentMessage(transport: name, id: reply.header("X-Message-Id"))
    }

    private struct Failure: Decodable {
        struct Detail: Decodable {
            var message: String?
        }

        var errors: [Detail]
    }

    private struct Payload: Encodable {
        struct Contact: Encodable {
            var email: String
            var name: String?

            init(_ mailbox: Mailbox) {
                email = mailbox.address
                name = mailbox.nonEmptyName
            }
        }

        struct Personalization: Encodable {
            var to: [Contact]
            var cc: [Contact]?
            var bcc: [Contact]?
        }

        struct Content: Encodable {
            var type: String
            var value: String
        }

        struct Attachment: Encodable {
            var filename: String
            var type: String
            var content: Data
            var disposition: String
            var contentID: String?

            enum CodingKeys: String, CodingKey {
                case filename, type, content, disposition
                case contentID = "content_id"
            }
        }

        var personalizations: [Personalization]
        var from: Contact
        var replyToList: [Contact]?
        var subject: String
        var content: [Content]
        var headers: [String: String]?
        var attachments: [Attachment]?

        enum CodingKeys: String, CodingKey {
            case personalizations, from, subject, content, headers, attachments
            case replyToList = "reply_to_list"
        }

        init(_ email: Email, headers: [String: String]?) {
            func list(_ mailboxes: [Mailbox]) -> [Contact]? {
                mailboxes.isEmpty ? nil : mailboxes.map(Contact.init)
            }
            personalizations = [
                Personalization(to: email.to.map(Contact.init), cc: list(email.cc), bcc: list(email.bcc)),
            ]
            from = Contact(email.from)
            replyToList = list(email.replyTo)
            subject = email.subject.singleLine
            // The API wants the text first, and refuses empty values.
            content = [("text/plain", email.textBody), ("text/html", email.htmlBody)].compactMap { type, value in
                value.flatMap { $0.isEmpty ? nil : Content(type: type, value: $0) }
            }
            self.headers = headers
            attachments = email.attachments.isEmpty ? nil : email.attachments.map {
                Attachment(
                    filename: $0.filename.singleLine,
                    type: $0.contentType,
                    content: Data($0.data),
                    disposition: $0.contentID == nil ? "attachment" : "inline",
                    contentID: $0.contentID
                )
            }
        }
    }
}
