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
    /// Handles `ses://ID:SECRET@default`, `ses+https://` and `ses+api://`,
    /// which are equivalent, and `ses+smtp://USER:PASS@default` and
    /// `ses+smtps://` which use the SMTP server of SES.
    ///
    /// Options: `region` (`eu-west-1` by default) and
    /// `session_token`. Without credentials in the DSN, the usual
    /// `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`
    /// environment variables are read. IAM roles are not supported.
    public static var ses: MailProvider { ses(httpClient: .shared) }

    public static func ses(httpClient: HTTPClient) -> MailProvider {
        ses(httpClient: httpClient, environment: ProcessInfo.processInfo.environment)
    }

    static func ses(httpClient: HTTPClient, environment: [String: String]) -> MailProvider {
        MailProvider(schemes: ["ses", "ses+api", "ses+https", "ses+smtp", "ses+smtps"]) { dsn, logger in
            let region = dsn.options["region"].flatMap { $0.isEmpty ? nil : $0 } ?? "eu-west-1"
            let domain = SESTransport.domain(region: region)
            if dsn.scheme.hasPrefix("ses+smtp") {
                return try SMTPTransport(
                    relay: dsn,
                    configuration: SMTPConfiguration(
                        hostname: dsn.host == "default" ? "email-smtp.\(region).\(domain)" : dsn.host,
                        credentials: .init(
                            username: try dsn.requiredUser("an SMTP user name"),
                            password: try dsn.requiredPassword("an SMTP password")
                        )
                    ),
                    logger: logger
                )
            }
            return SESTransport(
                credentials: try credentials(for: dsn, environment: environment),
                region: region,
                endpoint: dsn.origin(defaultHost: "email.\(region).\(domain)"),
                name: dsn.scheme,
                sender: HTTPSender(client: httpClient)
            )
        }
    }

    static func credentials(
        for dsn: TransportDSN,
        environment: [String: String]
    ) throws(MailerDSNError) -> SESTransport.Credentials {
        if dsn.user != nil || dsn.password != nil {
            return SESTransport.Credentials(
                accessKeyID: try dsn.requiredUser("an access key ID"),
                secretAccessKey: try dsn.requiredPassword("a secret access key"),
                sessionToken: dsn.options["session_token"]
            )
        }
        guard let id = environment["AWS_ACCESS_KEY_ID"], let secret = environment["AWS_SECRET_ACCESS_KEY"] else {
            throw MailerDSNError(
                "SES needs credentials, in the DSN or in AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY. IAM roles are not supported."
            )
        }
        return SESTransport.Credentials(
            accessKeyID: id,
            secretAccessKey: secret,
            sessionToken: environment["AWS_SESSION_TOKEN"]
        )
    }
}

/// Sends messages through the API of Amazon SES (version 2), as raw MIME.
///
/// SES replaces the `Message-ID` and `Date` headers. The `envelopeSender`
/// of a message receives bounce notifications, and must be verified in SES.
public struct SESTransport: MailTransport {
    public struct Credentials: Sendable, CustomStringConvertible {
        public var accessKeyID: String
        public var secretAccessKey: String
        public var sessionToken: String?

        public init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
            self.accessKeyID = accessKeyID
            self.secretAccessKey = secretAccessKey
            self.sessionToken = sessionToken
        }

        /// Never reveals the keys.
        public var description: String {
            "Credentials(<redacted>)"
        }
    }

    public let name: String
    private let credentials: Credentials
    private let region: String
    private let endpoint: String
    private let sender: HTTPSender
    private let now: @Sendable () -> Date

    /// - Parameter endpoint: `nil` uses the public endpoint of the region.
    public init(
        credentials: Credentials,
        region: String,
        endpoint: String? = nil,
        httpClient: HTTPClient = .shared
    ) {
        self.init(
            credentials: credentials,
            region: region,
            endpoint: endpoint ?? "https://email.\(region).\(Self.domain(region: region))",
            name: "ses+https",
            sender: HTTPSender(client: httpClient)
        )
    }

    package init(
        credentials: Credentials,
        region: String,
        endpoint: String,
        name: String,
        sender: HTTPSender,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.credentials = credentials
        self.region = region
        self.endpoint = endpoint
        self.name = name
        self.sender = sender
        self.now = now
    }

    static func domain(region: String) -> String {
        region.hasPrefix("cn-") ? "amazonaws.com.cn" : "amazonaws.com"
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

        let path = "/v2/email/outbound-emails"
        let body = JSONPayload.encode(Payload(
            // Bcc recipients are only listed here, not in the message.
            Destination: .init(ToAddresses: email.recipients.map(\.address)),
            Content: .init(Raw: .init(data: Data(message.utf8))),
            FeedbackForwardingEmailAddress: email.envelopeSender
        ))
        let signature = AWSSignature(
            credentials: credentials,
            region: region,
            service: "ses",
            date: now()
        )
        let host = endpoint.firstRange(of: "://").map { String(endpoint[$0.upperBound...]) } ?? endpoint
        let headers = signature.headers(
            method: "POST",
            host: host,
            path: path,
            headers: [("Content-Type", "application/json")],
            body: body
        )
        let reply = try await sender.post(
            HTTPRequest(url: endpoint + path, headers: headers, body: body),
            transport: name,
            failure: Self.failure
        )
        return SentMessage(transport: name, id: reply.decoded(as: Success.self)?.MessageId)
    }

    private static func failure(_ reply: HTTPReply) -> ProviderFailure {
        let body = reply.decoded(as: Failure.self)
        // Such as "MessageRejected:http://internal.amazon.com/…" or
        // "com.amazonaws.sesv2#MessageRejected".
        let code = (reply.header("x-amzn-ErrorType") ?? body?.type)
            .flatMap { $0.split(separator: ":").first }
            .flatMap { $0.split(separator: "#").last }
            .map(String.init)
        let verdict: ProviderFailure.Verdict? = switch code {
        case "AccountSuspendedException", "SendingPausedException": .account
        case "LimitExceededException", "ThrottlingException", "Throttling": .transient
        default: nil
        }
        return ProviderFailure(code: code, message: body?.message ?? body?.Message, verdict: verdict)
    }

    private struct Success: Decodable {
        var MessageId: String
    }

    private struct Failure: Decodable {
        var type: String?
        var message: String?
        var Message: String?

        enum CodingKeys: String, CodingKey {
            case type = "__type"
            case message, Message
        }
    }

    /// Property names are the ones of the API.
    private struct Payload: Encodable {
        struct Recipients: Encodable {
            var ToAddresses: [String]
        }

        struct MessageContent: Encodable {
            struct RawMessage: Encodable {
                var data: Data

                enum CodingKeys: String, CodingKey {
                    case data = "Data"
                }
            }

            var Raw: RawMessage
        }

        var Destination: Recipients
        var Content: MessageContent
        var FeedbackForwardingEmailAddress: String?
    }
}
