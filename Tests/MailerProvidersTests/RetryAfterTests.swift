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

import Foundation
import Mailer
import MailerHTTP
import MailerMailjet
import MailerPostmark
import Testing

@Suite("Retry-After")
struct RetryAfterTests {
    /// Sun, 06 Nov 1994 08:49:37 GMT
    private let now = Date(timeIntervalSince1970: 784_111_777)

    @Test("Seconds and dates are understood", arguments: [
        ("120", Duration.seconds(120)),
        (" 0 ", .seconds(0)),
        ("Sun, 06 Nov 1994 08:50:37 GMT", .seconds(60)),
        ("Sun, 06 Nov 1994 08:00:00 GMT", .seconds(0)),
        ("9999999999999", .seconds(86_400)),
        ("Fri, 31 Dec 9999 23:59:59 GMT", .seconds(86_400)),
    ])
    func valid(value: String, expected: Duration) {
        let reply = HTTPReply(status: 429, headers: [("retry-after", value)], body: [])
        #expect(reply.retryAfter(now: now) == expected)
    }

    @Test("Anything else is ignored", arguments: ["", "-5", "soon", "1.5", "99999999999999999999999"])
    func invalid(value: String) {
        let reply = HTTPReply(status: 429, headers: [("Retry-After", value)], body: [])
        #expect(reply.retryAfter(now: now) == nil)
    }

    @Test("Only transient errors have a delay", arguments: [
        (429, Duration.seconds(30)), (503, .seconds(30)), (422, nil), (401, nil),
    ])
    func classification(status: Int, expected: Duration?) async {
        let stub = HTTPStub(status: status, headers: [("Retry-After", "30")])
        let transport = PostmarkTransport(serverToken: "KEY", messageStream: nil, endpoint: "https://pm.test", sender: stub.sender)
        let error = await #expect(throws: MailerError.self) { try await transport.send(.simple) }
        #expect(error?.retryAfter == expected)
    }

    @Test("A message refused inside a successful reply keeps the delay")
    func mailjet() async {
        let stub = HTTPStub(
            headers: [("Retry-After", "30")],
            body: #"{"Messages":[{"Status":"error","Errors":[{"StatusCode":429}]}]}"#
        )
        let transport = MailjetTransport(apiKey: "K", secretKey: "S", sandbox: false, endpoint: "https://mj.test", sender: stub.sender)
        let error = await #expect(throws: MailerError.self) { try await transport.send(.simple) }
        #expect(error?.retryAfter == .seconds(30))
    }
}
