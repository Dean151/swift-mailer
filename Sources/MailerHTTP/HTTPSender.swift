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
import NIOCore

package struct HTTPRequest: Sendable {
    package var url: String
    package var headers: [(name: String, value: String)]
    package var body: [UInt8]

    package init(url: String, headers: [(name: String, value: String)], body: [UInt8]) {
        self.url = url
        self.headers = headers
        self.body = body
    }
}

package struct HTTPReply: Sendable {
    package var status: Int
    package var headers: [(name: String, value: String)]
    package var body: [UInt8]

    package init(status: Int, headers: [(name: String, value: String)] = [], body: [UInt8]) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    package func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    /// The `Retry-After` header, in seconds or as a date, up to one day: a
    /// wrong value must not set a provider aside forever.
    package func retryAfter(now: Date = Date()) -> Duration? {
        guard let value = header("Retry-After")?.trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        let day = 86_400
        if let seconds = Int(value) {
            return seconds < 0 ? nil : .seconds(min(seconds, day))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value) else {
            return nil
        }
        let seconds = date.timeIntervalSince(now).rounded(.up)
        return .seconds(Int(min(max(seconds, 0), Double(day))))
    }

    package func decoded<Value: Decodable>(as type: Value.Type) -> Value? {
        try? JSONDecoder().decode(type, from: Data(body))
    }
}

/// What a provider says about a refused message.
package struct ProviderFailure: Sendable {
    /// How the failure must be classified, when the status is not enough.
    package enum Verdict: Sendable {
        case transient
        case account
    }

    package var code: String?
    package var message: String?
    package var verdict: Verdict?

    package init(code: String? = nil, message: String? = nil, verdict: Verdict? = nil) {
        self.code = code
        self.message = message
        self.verdict = verdict
    }
}

/// Posts requests and maps every failure onto `MailerError`. This is the
/// single place where HTTP failures are classified.
package struct HTTPSender: Sendable {
    private let execute: @Sendable (HTTPRequest) async throws -> HTTPReply

    /// Tests inject their own `execute`.
    package init(execute: @escaping @Sendable (HTTPRequest) async throws -> HTTPReply) {
        self.execute = execute
    }

    package init(client: HTTPClient, timeout: TimeAmount = .seconds(30)) {
        self.init { request in
            var clientRequest = HTTPClientRequest(url: request.url)
            clientRequest.method = .POST
            for header in request.headers {
                clientRequest.headers.add(name: header.name, value: header.value)
            }
            clientRequest.body = .bytes(request.body)

            let response = try await client.execute(clientRequest, timeout: timeout)
            let status = Int(response.status.code)
            var body: [UInt8] = []
            do {
                body = Array(try await response.body.collect(upTo: 1 << 20).readableBytesView)
            } catch {
                // The status already tells the outcome. Failing here would
                // make callers send an accepted message again.
            }
            return HTTPReply(
                status: status,
                headers: response.headers.map { (name: $0.name, value: $0.value) },
                body: body
            )
        }
    }

    /// - Returns: The reply, whose status is always 2xx.
    package func post(
        _ request: HTTPRequest,
        transport: String,
        failure parseFailure: (HTTPReply) -> ProviderFailure
    ) async throws(MailerError) -> HTTPReply {
        let reply: HTTPReply
        do {
            reply = try await execute(request)
        } catch {
            throw Self.map(error, transport: transport)
        }
        guard !(200..<300).contains(reply.status) else {
            return reply
        }

        throw Self.error(for: parseFailure(reply), reply: reply, transport: transport)
    }

    package static func error(for failure: ProviderFailure, reply: HTTPReply, transport: String) -> MailerError {
        let status = reply.status
        let isAccount = failure.verdict == .account || [401, 402, 403].contains(status)
        let isTransient = failure.verdict == .transient || [408, 425, 429].contains(status) || status >= 500
        return MailerError(
            isAccount && !isTransient ? .accountRejected : .rejected,
            isTransient: isTransient,
            retryAfter: isTransient ? reply.retryAfter() : nil,
            transport: transport,
            status: status,
            providerCode: failure.code,
            providerMessage: failure.message
        )
    }

    private static func map(_ error: any Error, transport: String) -> MailerError {
        let kind: MailerError.Kind = switch error {
        case is CancellationError:
            .cancelled
        case let error as HTTPClientError where error == .cancelled:
            .cancelled
        case let error as HTTPClientError where [
            .deadlineExceeded, .connectTimeout, .readTimeout, .writeTimeout,
            .tlsHandshakeTimeout, .getConnectionFromPoolTimeout,
        ].contains(error):
            .timeout
        default:
            .connectionFailed
        }
        return MailerError(kind, transport: transport, underlyingError: error)
    }
}
