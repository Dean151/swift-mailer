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
    /// Handles `brevo+api://KEY@default`, and `brevo://USER:PASS@default`
    /// and `brevo+smtp://` which use Brevo's SMTP server.
    public static var brevo: MailProvider { brevo(httpClient: .shared) }

    public static func brevo(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["brevo", "brevo+api", "brevo+smtp"]) { dsn, logger in
            if dsn.scheme == "brevo+api" {
                return BrevoTransport(
                    apiKey: try dsn.requiredUser("an API key"),
                    endpoint: dsn.origin(defaultHost: "api.brevo.com"),
                    httpClient: httpClient
                )
            }
            return try SMTPTransport(
                relay: dsn,
                configuration: SMTPConfiguration(
                    hostname: "smtp-relay.brevo.com",
                    credentials: .init(
                        username: try dsn.requiredUser("an SMTP login"),
                        password: try dsn.requiredPassword("an SMTP key")
                    )
                ),
                logger: logger
            )
        }
    }
}

/// Sends messages through Brevo's transactional e-mail API.
///
/// The API has no inline images and accepts a single `Reply-To` address:
/// messages that need more fail with `MailerError.Kind.unsupported`. It
/// also deduces the type of attachments from their file name. The `date`,
/// `messageID` and `envelopeSender` of a message are ignored: Brevo sets
/// them itself. `brevo+smtp` has none of these limits.
public struct BrevoTransport: MailTransport {
    public let name = "brevo+api"
    private let apiKey: String
    private let endpoint: String
    private let sender: HTTPSender

    public init(
        apiKey: String,
        endpoint: String = "https://api.brevo.com",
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
        guard email.attachments.allSatisfy({ $0.disposition == .attachment }) else {
            throw MailerError(.unsupported("The Brevo API does not support inline images."), transport: name)
        }
        guard email.replyTo.count <= 1 else {
            throw MailerError(.unsupported("The Brevo API accepts a single Reply-To address."), transport: name)
        }
        let request = HTTPRequest(
            url: endpoint + "/v3/smtp/email",
            headers: [
                ("Accept", "application/json"),
                ("Content-Type", "application/json"),
                ("api-key", apiKey),
            ],
            body: JSONPayload.encode(Payload(email, headers: try email.headerDictionary(transport: name)))
        )
        let reply = try await sender.post(request, transport: name) { reply in
            let failure = reply.decoded(as: Failure.self)
            let accountCodes = ["not_enough_credits", "Insufficient credits", "unauthorized", "permission_denied"]
            return ProviderFailure(
                code: failure?.code,
                message: failure?.message,
                verdict: failure?.code.map(accountCodes.contains) == true ? .account : nil
            )
        }
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.messageId)
    }

    private struct Success: Decodable {
        var messageId: String
    }

    private struct Failure: Decodable {
        var code: String?
        var message: String?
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

        struct Attachment: Encodable {
            var name: String
            var content: Data
        }

        var sender: Contact
        var to: [Contact]
        var cc: [Contact]?
        var bcc: [Contact]?
        var replyTo: Contact?
        var subject: String
        var textContent: String?
        var htmlContent: String?
        var headers: [String: String]?
        var attachment: [Attachment]?

        init(_ email: Email, headers: [String: String]?) {
            func list(_ mailboxes: [Mailbox]) -> [Contact]? {
                mailboxes.isEmpty ? nil : mailboxes.map(Contact.init)
            }
            sender = Contact(email.from)
            to = email.to.map(Contact.init)
            cc = list(email.cc)
            bcc = list(email.bcc)
            replyTo = email.replyTo.first.map(Contact.init)
            subject = email.subject.singleLine
            textContent = email.textBody
            htmlContent = email.htmlBody
            self.headers = headers
            attachment = email.attachments.isEmpty ? nil : email.attachments.map {
                Attachment(name: $0.filename.singleLine, content: Data($0.data))
            }
        }
    }
}
