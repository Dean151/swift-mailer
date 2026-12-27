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
    /// Handles `resend+api://KEY@default`, and `resend://resend:KEY@default`
    /// and `resend+smtp://` which use Resend's SMTP server.
    public static var resend: MailProvider { resend(httpClient: .shared) }

    public static func resend(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["resend", "resend+api", "resend+smtp"]) { dsn, logger in
            if dsn.scheme == "resend+api" {
                return ResendTransport(
                    apiKey: try dsn.requiredUser("an API key"),
                    endpoint: dsn.origin(defaultHost: "api.resend.com"),
                    httpClient: httpClient
                )
            }
            return try SMTPTransport(
                relay: dsn,
                configuration: SMTPConfiguration(
                    hostname: "smtp.resend.com",
                    credentials: .init(username: "resend", password: try dsn.requiredPassword("an API key"))
                ),
                logger: logger
            )
        }
    }
}

/// Sends messages through Resend's API.
///
/// The `date` and `envelopeSender` of a message are ignored: Resend sets
/// them itself.
public struct ResendTransport: MailTransport {
    public let name = "resend+api"
    private let apiKey: String
    private let endpoint: String
    private let sender: HTTPSender

    public init(
        apiKey: String,
        endpoint: String = "https://api.resend.com",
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
        var headers = try email.headerDictionary(transport: name) ?? [:]
        if let messageID = email.messageID {
            headers["Message-ID"] = "<\(messageID)>"
        }
        let request = HTTPRequest(
            url: endpoint + "/emails",
            headers: [
                ("Authorization", "Bearer \(apiKey)"),
                ("Content-Type", "application/json"),
                // Resend refuses requests without a user agent.
                ("User-Agent", "swift-mailer"),
            ],
            body: JSONPayload.encode(Payload(email, headers: headers.isEmpty ? nil : headers))
        )
        let reply = try await sender.post(request, transport: name) { reply in
            let failure = reply.decoded(as: Failure.self)
            return ProviderFailure(code: failure?.name, message: failure?.message)
        }
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.id)
    }

    private struct Success: Decodable {
        var id: String
    }

    private struct Failure: Decodable {
        var name: String?
        var message: String?
    }

    private struct Payload: Encodable {
        struct Attachment: Encodable {
            var filename: String
            var content: Data
            var contentType: String
            var contentID: String?

            enum CodingKeys: String, CodingKey {
                case filename, content
                case contentType = "content_type"
                case contentID = "content_id"
            }
        }

        var from: String
        var to: [String]
        var cc: [String]?
        var bcc: [String]?
        var replyTo: [String]?
        var subject: String
        var text: String?
        var html: String?
        var headers: [String: String]?
        var attachments: [Attachment]?

        enum CodingKeys: String, CodingKey {
            case from, to, cc, bcc, subject, text, html, headers, attachments
            case replyTo = "reply_to"
        }

        init(_ email: Email, headers: [String: String]?) {
            func list(_ mailboxes: [Mailbox]) -> [String]? {
                mailboxes.isEmpty ? nil : mailboxes.map(\.formatted)
            }
            from = email.from.formatted
            to = email.to.map(\.formatted)
            cc = list(email.cc)
            bcc = list(email.bcc)
            replyTo = list(email.replyTo)
            subject = email.subject.singleLine
            text = email.textBody
            html = email.htmlBody
            self.headers = headers
            attachments = email.attachments.isEmpty ? nil : email.attachments.map {
                Attachment(
                    filename: $0.filename.singleLine,
                    content: Data($0.data),
                    contentType: $0.contentType,
                    contentID: $0.contentID
                )
            }
        }
    }
}
