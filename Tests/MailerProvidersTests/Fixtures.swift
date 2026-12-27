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
import NIOConcurrencyHelpers
import Testing

extension Tag {
    @Tag static var networking: Self
}

/// Records requests and gives the same reply to all of them.
final class HTTPStub: Sendable {
    private let recorded = NIOLockedValueBox<[HTTPRequest]>([])
    private let reply: HTTPReply

    init(status: Int = 200, headers: [(name: String, value: String)] = [], body: String = "{}") {
        reply = HTTPReply(status: status, headers: headers, body: Array(body.utf8))
    }

    var requests: [HTTPRequest] { recorded.withLockedValue { $0 } }

    var sender: HTTPSender {
        HTTPSender { request in
            self.recorded.withLockedValue { $0.append(request) }
            return self.reply
        }
    }
}

extension HTTPRequest {
    func header(_ name: String) -> String? {
        headers.first { $0.name == name }?.value
    }

    var text: String { String(decoding: body, as: UTF8.self) }
}

/// Compares JSON documents, whatever the order of their keys.
func expectJSON(_ body: [UInt8], equals expected: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let actual = try JSONSerialization.jsonObject(with: Data(body)) as? NSDictionary
    let expected = try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
    #expect(actual != nil && actual == expected, "Got \(String(decoding: body, as: UTF8.self))", sourceLocation: sourceLocation)
}

extension Email {
    /// Uses every feature that all the JSON APIs support.
    static let full = Email(
        from: Mailbox("contact@example.com", name: "Example, Inc."),
        to: [Mailbox("zoe@example.org", name: "Zoé"), "bob@example.org"],
        cc: ["cc@example.org"],
        bcc: ["bcc@example.org"],
        replyTo: ["reply@example.com"],
        subject: "Facture\r\nBcc: x",
        body: .alternative(text: "Bonjour", html: "<p>Bonjour</p>"),
        attachments: [Attachment(filename: "a.txt", contentType: "text/plain", data: Array("Hi!".utf8))],
        additionalHeaders: [Header("X-Test", "é")]
    )

    static let simple = Email(from: "contact@example.com", to: ["zoe@example.org"], subject: "S", body: .text("T"))

    static let inlineImage = Email(
        from: "contact@example.com", to: ["zoe@example.org"], subject: "S",
        body: .html(#"<img src="cid:logo">"#),
        attachments: [Attachment(filename: "l.png", contentType: "image/png", data: [1], disposition: .inline(contentID: "logo"))]
    )
}
