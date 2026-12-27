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
import MailerMailgun
import MailerMailjet
import MailerPostmark
import MailerResend
import MailerScaleway
import MailerSendGrid
import MailerSES
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing

@Suite("Providers from a DSN")
struct ProviderDSNTests {
    private let providers: [MailProvider] = [.ses, .postmark, .resend, .mailgun, .brevo, .mailjet, .sendgrid, .scaleway]

    @Test("Every documented scheme gives a transport", arguments: [
        "ses://ID:SECRET@default", "ses+https://ID:SECRET@default?region=eu-west-3", "ses+api://ID:SECRET@default",
        "ses+smtp://U:P@default", "ses+smtps://U:P@default",
        "postmark://KEY@default", "postmark+api://KEY@default?message_stream=x",
        "postmark+smtp://KEY@default", "postmark+smtps://KEY@default",
        "resend://resend:KEY@default", "resend+smtp://resend:KEY@default", "resend+api://KEY@default",
        "mailgun://KEY:example.com@default?region=eu", "mailgun+api://KEY:example.com@default",
        "mailgun+https://KEY:example.com@default", "mailgun+smtp://U:P@default", "mailgun+smtps://U:P@default",
        "brevo://U:P@default", "brevo+smtp://U:P@default", "brevo+api://KEY@default",
        "mailjet://K:S@default", "mailjet+api://K:S@default?sandbox=1", "mailjet+smtp://K:S@default", "mailjet+smtps://K:S@default",
        "sendgrid://K@default", "sendgrid+api://K@default?region=eu", "sendgrid+smtp://K@default", "sendgrid+smtps://K@default",
        "scaleway://P:S@default", "scaleway+api://P:S@default", "scaleway+smtp://P:S@default", "scaleway+smtps://P:S@default",
    ])
    func schemes(dsn: String) throws {
        let mailer = try Mailer(dsn: dsn, providers: providers)
        #expect(mailer.transport.name == String(dsn.prefix { $0 != ":" }))
    }

    @Test("Missing credentials are reported", arguments: [
        "postmark+api://default", "resend+api://default", "resend://KEY@default",
        "mailgun://KEY@default", "brevo+api://default", "brevo://U@default", "ses://ID@default",
        "mailjet+api://K@default", "sendgrid+api://default", "scaleway://P@default",
    ])
    func missingCredentials(dsn: String) {
        #expect(throws: MailerDSNError.self) { try Mailer(dsn: dsn, providers: providers) }
    }
}

/// Answers every HTTP request with the same status and body, or never.
private final class LocalServer: Sendable {
    private final class Handler: ChannelInboundHandler, Sendable {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let server: LocalServer
        init(server: LocalServer) { self.server = server }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case let .head(head):
                server.heads.withLockedValue { $0.append(head) }
            case .body:
                break
            case .end:
                guard let status = server.status else { return }
                let body = ByteBuffer(string: #"{"ErrorCode":0,"MessageID":"id-1"}"#)
                let headers: HTTPHeaders = ["Content-Length": "\(body.readableBytes)"]
                context.write(wrapOutboundOut(.head(.init(version: .http1_1, status: status, headers: headers))), promise: nil)
                context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            }
        }
    }

    let heads = NIOLockedValueBox<[HTTPRequestHead]>([])
    private let status: HTTPResponseStatus?

    private init(status: HTTPResponseStatus?) { self.status = status }

    static func run(status: HTTPResponseStatus?, _ body: (LocalServer, String) async throws -> Void) async throws {
        let server = LocalServer(status: status)
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMap {
                    channel.pipeline.addHandler(Handler(server: server))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(channel.localAddress?.port)
        do {
            try await body(server, "http://127.0.0.1:\(port)")
        } catch {
            try? await channel.close()
            throw error
        }
        try await channel.close()
    }
}

@Suite("AsyncHTTPClient", .tags(.networking), .timeLimit(.minutes(1)))
struct HTTPSenderTests {
    @Test("A message goes through a real HTTP exchange")
    func success() async throws {
        try await LocalServer.run(status: .ok) { server, endpoint in
            let sent = try await PostmarkTransport(serverToken: "KEY", endpoint: endpoint).send(.simple)
            #expect(sent.id == "id-1")
            let head = try #require(server.heads.withLockedValue { $0.first })
            #expect(head.method == .POST)
            #expect(head.uri == "/email")
            #expect(head.headers.first(name: "X-Postmark-Server-Token") == "KEY")
        }
    }

    /// SES signs the host, so it must be the one the client really sends.
    @Test("The host header is the one SES signs")
    func signedHost() async throws {
        try await LocalServer.run(status: .ok) { server, endpoint in
            let transport = SESTransport(
                credentials: .init(accessKeyID: "A", secretAccessKey: "B"), region: "eu-west-1", endpoint: endpoint
            )
            try await transport.send(.simple)
            let head = try #require(server.heads.withLockedValue { $0.first })
            #expect(head.headers["Host"] == [String(endpoint.dropFirst("http://".count))])
        }
    }

    @Test("A server error is transient")
    func serverError() async throws {
        try await LocalServer.run(status: .serviceUnavailable) { _, endpoint in
            let transport = PostmarkTransport(serverToken: "KEY", endpoint: endpoint)
            let error = await #expect(throws: MailerError.self) { try await transport.send(.simple) }
            #expect(error?.status == 503)
            #expect(error?.isTransient == true)
        }
    }

    @Test("A silent server is a transient timeout")
    func timeout() async throws {
        try await LocalServer.run(status: nil) { _, endpoint in
            let sender = HTTPSender(client: .shared, timeout: .milliseconds(200))
            let transport = PostmarkTransport(serverToken: "KEY", messageStream: nil, endpoint: endpoint, sender: sender)
            let error = await #expect(throws: MailerError.self) { try await transport.send(.simple) }
            #expect(error?.kind == .timeout)
            #expect(error?.isTransient == true)
        }
    }

    @Test("Cancelling the task stops the failover")
    func cancellation() async throws {
        try await LocalServer.run(status: nil) { server, endpoint in
            let backup = InMemoryTransport()
            let transport = FailoverTransport([PostmarkTransport(serverToken: "KEY", endpoint: endpoint), backup])
            let task = Task { try await transport.send(.simple) }
            while server.heads.withLockedValue({ $0.isEmpty }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            task.cancel()
            let error = await #expect(throws: MailerError.self) { try await task.value }
            #expect(error?.kind == .cancelled)
            #expect(backup.sent.isEmpty)
        }
    }
}
