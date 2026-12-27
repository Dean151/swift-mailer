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
    /// Handles `scaleway://PROJECT_ID:SECRET@default` and `scaleway+api://`,
    /// which are equivalent, and `scaleway+smtp://PROJECT_ID:SECRET@default`
    /// and `scaleway+smtps://` which use Scaleway's SMTP server.
    public static var scaleway: MailProvider { scaleway(httpClient: .shared) }

    public static func scaleway(httpClient: HTTPClient) -> MailProvider {
        MailProvider(schemes: ["scaleway", "scaleway+api", "scaleway+smtp", "scaleway+smtps"]) { dsn, logger in
            let projectID = try dsn.requiredUser("a project ID")
            let secretKey = try dsn.requiredPassword("an API secret key")
            if dsn.scheme.hasPrefix("scaleway+smtp") {
                return try SMTPTransport(
                    relay: dsn,
                    configuration: SMTPConfiguration(
                        hostname: "smtp.tem.scw.cloud",
                        credentials: .init(username: projectID, password: secretKey)
                    ),
                    logger: logger
                )
            }
            return ScalewayTransport(
                projectID: projectID,
                secretKey: secretKey,
                region: dsn.options["region"].flatMap { $0.isEmpty ? nil : $0 } ?? "fr-par",
                endpoint: dsn.origin(defaultHost: "api.scaleway.com"),
                name: dsn.scheme,
                sender: HTTPSender(client: httpClient)
            )
        }
    }
}

/// Sends messages through Scaleway's Transactional Email API.
///
/// The API has no inline images: messages with some fail with
/// `MailerError.Kind.unsupported`. The `date`, `messageID` and
/// `envelopeSender` of a message are ignored: Scaleway sets them itself.
public struct ScalewayTransport: MailTransport {
    public let name: String
    private let projectID: String
    private let secretKey: String
    private let region: String
    private let endpoint: String
    private let sender: HTTPSender

    public init(
        projectID: String,
        secretKey: String,
        region: String = "fr-par",
        endpoint: String = "https://api.scaleway.com",
        httpClient: HTTPClient = .shared
    ) {
        self.init(
            projectID: projectID, secretKey: secretKey, region: region, endpoint: endpoint,
            name: "scaleway+api", sender: HTTPSender(client: httpClient)
        )
    }

    package init(projectID: String, secretKey: String, region: String, endpoint: String, name: String, sender: HTTPSender) {
        self.projectID = projectID
        self.secretKey = secretKey
        self.region = region
        self.endpoint = endpoint
        self.name = name
        self.sender = sender
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try email.validateForJSON(transport: name)
        guard email.attachments.allSatisfy({ $0.disposition == .attachment }) else {
            throw MailerError(.unsupported("The Scaleway API does not support inline images."), transport: name)
        }
        let request = HTTPRequest(
            url: "\(endpoint)/transactional-email/v1alpha1/regions/\(region)/emails",
            headers: [
                ("Content-Type", "application/json"),
                ("X-Auth-Token", secretKey),
            ],
            body: JSONPayload.encode(Payload(email, projectID: projectID))
        )
        let reply = try await sender.post(request, transport: name) { reply in
            let failure = reply.decoded(as: Failure.self)
            return ProviderFailure(
                code: failure?.type,
                message: failure?.message,
                verdict: ["transient_state", "locked"].contains(failure?.type) ? .transient : nil
            )
        }
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.emails.first?.message_id)
    }

    private struct Success: Decodable {
        struct Accepted: Decodable {
            var message_id: String?
        }

        var emails: [Accepted]
    }

    private struct Failure: Decodable {
        var type: String?
        var message: String?
    }

    /// Property names are the ones of the API.
    private struct Payload: Encodable {
        struct Contact: Encodable {
            var email: String
            var name: String?

            init(_ mailbox: Mailbox) {
                email = mailbox.address
                name = mailbox.nonEmptyName
            }
        }

        struct Header: Encodable {
            var key: String
            var value: String
        }

        struct Attachment: Encodable {
            var name: String
            var type: String
            var content: Data
        }

        var project_id: String
        var from: Contact
        var to: [Contact]
        var cc: [Contact]?
        var bcc: [Contact]?
        var subject: String
        var text: String?
        var html: String?
        var additional_headers: [Header]?
        var attachments: [Attachment]?

        init(_ email: Email, projectID: String) {
            func list(_ mailboxes: [Mailbox]) -> [Contact]? {
                mailboxes.isEmpty ? nil : mailboxes.map(Contact.init)
            }
            project_id = projectID
            from = Contact(email.from)
            to = email.to.map(Contact.init)
            cc = list(email.cc)
            bcc = list(email.bcc)
            subject = email.subject.singleLine
            text = email.textBody
            html = email.htmlBody
            var headers = email.additionalHeaders.map { Header(key: $0.name, value: $0.value.singleLine) }
            if !email.replyTo.isEmpty {
                // Only possible as a raw header: names that would need
                // encoding are left out.
                let addresses = email.replyTo.map { $0.formatted.utf8.allSatisfy { $0 < 128 } ? $0.formatted : $0.address }
                headers.append(Header(key: "Reply-To", value: addresses.joined(separator: ", ")))
            }
            additional_headers = headers.isEmpty ? nil : headers
            attachments = email.attachments.isEmpty ? nil : email.attachments.map {
                Attachment(name: $0.filename.singleLine, type: $0.contentType, content: Data($0.data))
            }
        }
    }
}
