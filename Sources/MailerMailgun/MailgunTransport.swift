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
    /// Handles `mailgun://KEY:DOMAIN@default`, `mailgun+https://` and
    /// `mailgun+api://`, which are equivalent, and
    /// `mailgun+smtp://USER:PASS@default` and `mailgun+smtps://` which use
    /// Mailgun's SMTP server. Add `?region=eu` for European domains.
    public static var mailgun: MailProvider { mailgun(httpClient: .shared) }

    public static func mailgun(httpClient: HTTPClient) -> MailProvider {
        MailProvider(
            schemes: ["mailgun", "mailgun+api", "mailgun+https", "mailgun+smtp", "mailgun+smtps"]
        ) { dsn, logger in
            let region = dsn.options["region"].flatMap { $0.isEmpty || $0 == "us" ? nil : "\($0)." } ?? ""
            if dsn.scheme.hasPrefix("mailgun+smtp") {
                return try SMTPTransport(
                    relay: dsn,
                    configuration: SMTPConfiguration(
                        hostname: "smtp.\(region)mailgun.org",
                        security: .startTLS,
                        credentials: .init(
                            username: try dsn.requiredUser("an SMTP login"),
                            password: try dsn.requiredPassword("an SMTP password")
                        )
                    ),
                    logger: logger
                )
            }
            return MailgunTransport(
                apiKey: try dsn.requiredUser("an API key"),
                domain: try dsn.requiredPassword("a sending domain"),
                endpoint: dsn.origin(defaultHost: "api.\(region)mailgun.net"),
                name: dsn.scheme,
                sender: HTTPSender(client: httpClient)
            )
        }
    }
}

/// Sends messages through Mailgun's API, as raw MIME.
///
/// The `envelopeSender` of a message is ignored: Mailgun handles bounces.
public struct MailgunTransport: MailTransport {
    public let name: String
    private let apiKey: String
    private let domain: String
    private let endpoint: String
    private let sender: HTTPSender

    /// - Parameter endpoint: Use `https://api.eu.mailgun.net` for domains
    ///   hosted in Europe.
    public init(
        apiKey: String,
        domain: String,
        endpoint: String = "https://api.mailgun.net",
        httpClient: HTTPClient = .shared
    ) {
        self.init(apiKey: apiKey, domain: domain, endpoint: endpoint, name: "mailgun+https", sender: HTTPSender(client: httpClient))
    }

    package init(apiKey: String, domain: String, endpoint: String, name: String, sender: HTTPSender) {
        self.apiKey = apiKey
        self.domain = domain
        self.endpoint = endpoint
        self.name = name
        self.sender = sender
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        try email.validate()
        let message: String
        do {
            message = try email.rendered()
        } catch {
            throw MailerError(.invalidEmail(error.reason), transport: name)
        }

        // 122 random bits: it cannot appear in the message by accident.
        let boundary = "swift-mailer-\(UUID().uuidString)"
        // Bcc recipients are only listed here, not in the message.
        let recipients = email.recipients.map(\.address).joined(separator: ",")
        let body = """
        --\(boundary)\r
        Content-Disposition: form-data; name="to"\r
        \r
        \(recipients)\r
        --\(boundary)\r
        Content-Disposition: form-data; name="message"; filename="message.mime"\r
        Content-Type: message/rfc822\r
        \r
        \(message)\r
        --\(boundary)--\r

        """
        let pathDomain = domain.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? domain
        let request = HTTPRequest(
            url: "\(endpoint)/v3/\(pathDomain)/messages.mime",
            headers: [
                ("Authorization", "Basic " + Data("api:\(apiKey)".utf8).base64EncodedString()),
                ("Content-Type", "multipart/form-data; boundary=\(boundary)"),
            ],
            body: Array(body.utf8)
        )
        let reply = try await sender.post(request, transport: name) { reply in
            ProviderFailure(message: reply.decoded(as: Failure.self)?.message)
        }
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.id)
    }

    private struct Success: Decodable {
        var id: String
    }

    private struct Failure: Decodable {
        var message: String?
    }
}
