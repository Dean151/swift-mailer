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

/// A parsed mailer DSN. See <doc:DSNFormat> for the full syntax.
///
/// ```
/// smtp://user:pass@smtp.example.com:465
/// failover(postmark+api://KEY@default smtp://user:pass@smtp.example.com)
/// roundrobin(ses://ID:SECRET@default resend+api://KEY@default)?retry_period=15
/// ```
public indirect enum MailerDSN: Sendable, Equatable {
    case transport(TransportDSN)
    case failover([MailerDSN], retryPeriod: Duration?)
    case roundRobin([MailerDSN], retryPeriod: Duration?)

    public init(parsing string: String) throws(MailerDSNError) {
        var parser = Parser(rest: string[...])
        self = try parser.parse()
        parser.skipWhitespace()
        guard parser.rest.isEmpty else {
            throw MailerDSNError("There is unexpected text after the end of the DSN.")
        }
    }

    private struct Parser {
        var rest: Substring

        mutating func skipWhitespace() {
            rest = rest.drop(while: \.isWhitespace)
        }

        mutating func parse() throws(MailerDSNError) -> MailerDSN {
            skipWhitespace()
            let word = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if !word.isEmpty, rest[word.endIndex...].first == "(" {
                rest = rest[word.endIndex...].dropFirst()
                return try parseGroup(keyword: word)
            }
            return .transport(try TransportDSN(parsing: String(takeToken())))
        }

        private mutating func parseGroup(keyword: Substring) throws(MailerDSNError) -> MailerDSN {
            guard keyword == "failover" || keyword == "roundrobin" else {
                throw MailerDSNError("\"\(keyword)\" is not a valid keyword. Use \"failover\" or \"roundrobin\".")
            }
            var members: [MailerDSN] = []
            while true {
                skipWhitespace()
                guard let next = rest.first else {
                    throw MailerDSNError("\"\(keyword)(\" is never closed.")
                }
                if next == ")" {
                    rest = rest.dropFirst()
                    break
                }
                members.append(try parse())
            }
            guard !members.isEmpty else {
                throw MailerDSNError("\"\(keyword)()\" needs at least one transport.")
            }

            var retryPeriod: Duration?
            if rest.first == "?" {
                let options = TransportDSN.parseQuery(takeToken().dropFirst())
                guard options.count == 1, let seconds = options["retry_period"].flatMap({ Int($0) }), seconds >= 0 else {
                    throw MailerDSNError("\"\(keyword)\" only accepts \"retry_period\", in seconds.")
                }
                retryPeriod = .seconds(seconds)
            }
            return keyword == "failover"
                ? .failover(members, retryPeriod: retryPeriod)
                : .roundRobin(members, retryPeriod: retryPeriod)
        }

        /// Everything up to a space or a closing parenthesis.
        private mutating func takeToken() -> Substring {
            let token = rest.prefix { !$0.isWhitespace && $0 != ")" }
            rest = rest[token.endIndex...]
            return token
        }
    }
}

/// The DSN of a single transport: `scheme://user:password@host:port?option=value`.
///
/// Reserved characters in the user, the password and the options must be
/// percent-encoded.
public struct TransportDSN: Sendable, Equatable, CustomStringConvertible {
    public var scheme: String
    /// `default` stands for the provider's usual host.
    public var host: String
    public var user: String?
    public var password: String?
    public var port: Int?
    public var options: [String: String]

    public init(
        scheme: String,
        host: String,
        user: String? = nil,
        password: String? = nil,
        port: Int? = nil,
        options: [String: String] = [:]
    ) {
        self.scheme = scheme
        self.host = host
        self.user = user
        self.password = password
        self.port = port
        self.options = options
    }

    // Errors below never quote the string: a misplaced character can make
    // any part of it a piece of the password.
    public init(parsing string: String) throws(MailerDSNError) {
        guard let separator = string.firstRange(of: "://"), separator.lowerBound != string.startIndex,
              string[..<separator.lowerBound].utf8.allSatisfy({ Self.isSchemeCharacter($0) })
        else {
            throw MailerDSNError("A DSN must start with a scheme, such as \"smtp://\".")
        }
        scheme = string[..<separator.lowerBound].lowercased()

        let remainder = string[separator.upperBound...]
        let authority = remainder.prefix { !"/?#".contains($0) }
        let tail = remainder[authority.endIndex...]
        guard !tail.prefix(while: { $0 != "?" }).contains("@") else {
            throw MailerDSNError("The credentials contain a reserved character. Percent-encode them.")
        }

        var hostAndPort = authority
        if let at = authority.lastIndex(of: "@") {
            let credentials = authority[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            user = credentials[0].isEmpty ? nil : Self.percentDecoded(credentials[0])
            password = credentials.count < 2 || credentials[1].isEmpty ? nil : Self.percentDecoded(credentials[1])
            hostAndPort = authority[authority.index(after: at)...]
        }

        // The colons of an IPv6 address are inside brackets.
        if let colon = hostAndPort.lastIndex(of: ":"), !hostAndPort[colon...].contains("]") {
            guard let port = Int(hostAndPort[colon...].dropFirst()), (1...65535).contains(port) else {
                throw MailerDSNError("The port is invalid. Reserved characters in credentials must be percent-encoded.")
            }
            self.port = port
            hostAndPort = hostAndPort[..<colon]
        }
        guard !hostAndPort.isEmpty else {
            throw MailerDSNError("A DSN must contain a host. Use \"default\" for the provider's usual host.")
        }
        host = hostAndPort.hasPrefix("[") && hostAndPort.hasSuffix("]")
            ? String(hostAndPort.dropFirst().dropLast())
            : String(hostAndPort)

        options = tail.firstIndex(of: "?").map { start in
            Self.parseQuery(tail[start...].dropFirst().prefix { $0 != "#" })
        } ?? [:]
    }

    /// `1`, `true`, `on` and `yes` are true, any other value is false. An
    /// absent or empty option gives `defaultValue`.
    public func flag(_ option: String, default defaultValue: Bool) -> Bool {
        guard let value = options[option], !value.isEmpty else {
            return defaultValue
        }
        return ["1", "true", "on", "yes"].contains(value.lowercased())
    }

    /// The scheme, host and port. Never the credentials or the options.
    public var description: String {
        "\(scheme)://\(user == nil && password == nil ? "" : "<redacted>@")\(hostAndPort(host))"
    }

    /// The user, or an error naming what is missing.
    package func requiredUser(_ meaning: String) throws(MailerDSNError) -> String {
        guard let user else {
            throw MailerDSNError("The \"\(scheme)\" DSN needs \(meaning) as its user.")
        }
        return user
    }

    package func requiredPassword(_ meaning: String) throws(MailerDSNError) -> String {
        guard let password else {
            throw MailerDSNError("The \"\(scheme)\" DSN needs \(meaning) as its password.")
        }
        return password
    }

    /// The HTTPS origin to call: the host of the DSN, unless it is `default`.
    package func origin(defaultHost: String) -> String {
        "https://" + hostAndPort(host == "default" ? defaultHost : host)
    }

    private func hostAndPort(_ host: String) -> String {
        (host.contains(":") ? "[\(host)]" : host) + (port.map { ":\($0)" } ?? "")
    }

    private static func isSchemeCharacter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."):
            true
        default:
            false
        }
    }

    static func parseQuery(_ query: Substring) -> [String: String] {
        var options: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            options[percentDecoded(parts[0], plusIsSpace: true)] =
                parts.count > 1 ? percentDecoded(parts[1], plusIsSpace: true) : ""
        }
        return options
    }

    /// Leaves malformed escapes untouched. In a query, `+` is a
    /// space; in credentials, it is a plus sign.
    private static func percentDecoded(_ string: Substring, plusIsSpace: Bool = false) -> String {
        let bytes = Array(string.utf8)
        var output: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(plusIsSpace && bytes[index] == UInt8(ascii: "+") ? UInt8(ascii: " ") : bytes[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        Character(UnicodeScalar(byte)).hexDigitValue.map { UInt8($0) }
    }
}

/// A DSN that cannot be parsed, or that no provider can handle.
///
/// The reason never quotes credentials.
public struct MailerDSNError: Error, Sendable, Equatable, CustomStringConvertible {
    public var reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String {
        "MailerDSNError: \(reason)"
    }
}
