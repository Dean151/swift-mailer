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
    /// Handles `postmark+api://`, and `postmark://`, `postmark+smtp://` and
    /// `postmark+smtps://` which use Postmark's SMTP server.
    public static var postmark: MailProvider { postmark(httpClient: .shared) }

    public static func postmark(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["postmark", "postmark+api", "postmark+smtp", "postmark+smtps"]) { dsn, logger in
            let token = try dsn.requiredUser("a server token")
            let messageStream = dsn.options["message_stream"]
            if dsn.scheme == "postmark+api" {
                return PostmarkTransport(
                    serverToken: token,
                    messageStream: messageStream,
                    endpoint: dsn.origin(defaultHost: "api.postmarkapp.com"),
                    httpClient: httpClient
                )
            }
            return try SMTPTransport(
                relay: dsn,
                configuration: SMTPConfiguration(
                    hostname: "smtp.postmarkapp.com",
                    security: .startTLS,
                    credentials: .init(username: token, password: token)
                ),
                providerHeaders: messageStream.map { [Email.Header("X-PM-Message-Stream", $0)] } ?? [],
                logger: logger
            )
        }
    }
}

/// Sends messages through Postmark's e-mail API.
///
/// The `date` and `envelopeSender` of a message are ignored: Postmark sets
/// them itself.
public struct PostmarkTransport: MailTransport {
    public let name = "postmark+api"
    private let serverToken: String
    private let messageStream: String?
    private let endpoint: String
    private let sender: HTTPSender

    /// - Parameter messageStream: `nil` uses the default transactional stream.
    public init(
        serverToken: String,
        messageStream: String? = nil,
        endpoint: String = "https://api.postmarkapp.com",
        httpClient: HTTPClient = .shared
    ) {
        self.init(serverToken: serverToken, messageStream: messageStream, endpoint: endpoint, sender: HTTPSender(client: httpClient))
    }

    package init(serverToken: String, messageStream: String?, endpoint: String, sender: HTTPSender) {
        self.serverToken = serverToken
        self.messageStream = messageStream
        self.endpoint = endpoint
        self.sender = sender
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try email.validateForJSON(transport: name)
        let request = HTTPRequest(
            url: endpoint + "/email",
            headers: [
                ("Accept", "application/json"),
                ("Content-Type", "application/json"),
                ("X-Postmark-Server-Token", serverToken),
            ],
            body: JSONPayload.encode(Payload(email, messageStream: messageStream))
        )
        let reply = try await sender.post(request, transport: name) { reply in
            let failure = reply.decoded(as: Failure.self)
            return ProviderFailure(
                code: failure.map { String($0.ErrorCode) },
                message: failure?.Message,
                // Bad token, account pending approval, unauthorized IP.
                verdict: [10, 412, 413, 1480].contains(failure?.ErrorCode) ? .account : nil
            )
        }
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.MessageID)
    }

    private struct Success: Decodable {
        var MessageID: String
    }

    private struct Failure: Decodable {
        var ErrorCode: Int
        var Message: String?
    }

    /// Property names are the ones of the API.
    private struct Payload: Encodable {
        struct Header: Encodable {
            var Name: String
            var Value: String
        }

        struct Attachment: Encodable {
            var Name: String
            var Content: Data
            var ContentType: String
            var ContentID: String?
        }

        var From: String
        var To: String
        var Cc: String?
        var Bcc: String?
        var ReplyTo: String?
        var Subject: String
        var TextBody: String?
        var HtmlBody: String?
        var MessageStream: String?
        var Headers: [Header]?
        var Attachments: [Attachment]?

        init(_ email: Email, messageStream: String?) {
            func list(_ mailboxes: [Mailbox]) -> String? {
                mailboxes.isEmpty ? nil : mailboxes.map(\.formatted).joined(separator: ", ")
            }
            From = email.from.formatted
            To = list(email.to) ?? ""
            Cc = list(email.cc)
            Bcc = list(email.bcc)
            ReplyTo = list(email.replyTo)
            Subject = email.subject.singleLine
            TextBody = email.textBody
            HtmlBody = email.htmlBody
            MessageStream = messageStream
            var headers = email.additionalHeaders.map { Header(Name: $0.name, Value: $0.value.singleLine) }
            if let messageID = email.messageID {
                headers.append(Header(Name: "Message-ID", Value: "<\(messageID)>"))
            }
            Headers = headers.isEmpty ? nil : headers
            Attachments = email.attachments.isEmpty ? nil : email.attachments.map {
                Attachment(
                    Name: $0.filename.singleLine,
                    Content: Data($0.data),
                    ContentType: $0.contentType,
                    ContentID: $0.contentID.map { "cid:\($0)" }
                )
            }
        }
    }
}
