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

import Testing
@testable import Mailer

@Suite("DSN parsing")
struct MailerDSNTests {
    @Test("A transport DSN is split into its parts", arguments: [
        ("smtp://example.com", TransportDSN(scheme: "smtp", host: "example.com")),
        ("scheme://@localhost", TransportDSN(scheme: "scheme", host: "localhost")),
        ("scheme://:@localhost", TransportDSN(scheme: "scheme", host: "localhost")),
        ("scheme://user1:@localhost", TransportDSN(scheme: "scheme", host: "localhost", user: "user1")),
        ("scheme://:pass@localhost", TransportDSN(scheme: "scheme", host: "localhost", password: "pass")),
        ("smtp://user1:pass2@example.com:99", TransportDSN(scheme: "smtp", host: "example.com", user: "user1", password: "pass2", port: 99)),
        ("smtp://u%24er:pa%24s@gmail", TransportDSN(scheme: "smtp", host: "gmail", user: "u$er", password: "pa$s")),
        ("api://u%24er:pa%24s@mailgun?region=eu", TransportDSN(scheme: "api", host: "mailgun", user: "u$er", password: "pa$s", options: ["region": "eu"])),
        ("smtp://a@b.com:p:w@example.com", TransportDSN(scheme: "smtp", host: "example.com", user: "a@b.com", password: "p:w")),
        ("smtp://a+b:100%@example.com", TransportDSN(scheme: "smtp", host: "example.com", user: "a+b", password: "100%")),
        ("smtp://[::1]:1025", TransportDSN(scheme: "smtp", host: "::1", port: 1025)),
        ("x+api://K@default?a=1+2&b=%2B&c", TransportDSN(scheme: "x+api", host: "default", user: "K", options: ["a": "1 2", "b": "+", "c": ""])),
    ])
    func transport(string: String, expected: TransportDSN) throws {
        #expect(try MailerDSN(parsing: string) == .transport(expected))
    }

    @Test("Groups can be nested and have a retry period")
    func groups() throws {
        let a = MailerDSN.transport(TransportDSN(scheme: "dummy", host: "a"))
        let b = MailerDSN.transport(TransportDSN(scheme: "dummy", host: "b"))
        #expect(try MailerDSN(parsing: "failover(dummy://a dummy://b)") == .failover([a, b], retryPeriod: nil))
        #expect(try MailerDSN(parsing: "roundrobin(dummy://a dummy://b)?retry_period=15") == .roundRobin([a, b], retryPeriod: .seconds(15)))
        #expect(
            try MailerDSN(parsing: " roundrobin(dummy://a  failover(dummy://b dummy://a)?retry_period=5 dummy://b ) ")
                == .roundRobin([a, .failover([b, a], retryPeriod: .seconds(5)), b], retryPeriod: nil)
        )
    }

    @Test("Invalid DSNs are refused without revealing them", arguments: [
        "", "some://", "//sendmail", "file:///some/path", "something not a dsn",
        "dummy://a some garbage", "dummy://a)", "failover(dummy://a", "failover()", "foobar(dummy://a)",
        "failover(dummy://a)?retry_period=soon", "failover(dummy://a)?other=1",
        "smtp://user:SECRET/x@example.com", "smtp://user:SECRET#x@example.com",
        "smtp://user:SECRET/x", "smtp://example.com:0", "smtp://example.com:99999",
    ])
    func invalid(string: String) {
        let error = #expect(throws: MailerDSNError.self) { try MailerDSN(parsing: string) }
        #expect(error?.reason.contains("SECRET") == false)
    }

    @Test("The description hides credentials and options")
    func description() throws {
        let dsn = try TransportDSN(parsing: "ses://ID:SECRET@default:8443?session_token=TOKEN")
        #expect("\(dsn)" == "ses://<redacted>@default:8443")
    }

    @Test("Flags accept 1, true, on and yes", arguments: zip(
        ["1", "true", "on", "yes", "0", "false", "off", "no"],
        [true, true, true, true, false, false, false, false]
    ))
    func flags(value: String, expected: Bool) {
        let dsn = TransportDSN(scheme: "x", host: "y", options: ["enabled": value])
        #expect(dsn.flag("enabled", default: expected == false) == expected)
        #expect(dsn.flag("absent", default: expected) == expected)
    }
}
