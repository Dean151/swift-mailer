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

import Logging

/// Turns the DSN schemes of a provider into transports.
///
/// Each provider product adds its own: `import MailerPostmark` gives
/// `.postmark`. To support another service, create one:
///
/// ```swift
/// extension MailProvider {
///     static let acme = MailProvider(schemes: ["acme+api"]) { dsn, _ in
///         AcmeTransport(key: dsn.user ?? "")
///     }
/// }
/// ```
public struct MailProvider: Sendable {
    /// The lowercase schemes this provider handles, such as `postmark+api`.
    public var schemes: Set<String>
    /// Creates the transport for a DSN with one of ``schemes``.
    public var makeTransport: @Sendable (TransportDSN, Logger) throws -> any MailTransport

    public init(
        schemes: Set<String>,
        makeTransport: @escaping @Sendable (TransportDSN, Logger) throws -> any MailTransport
    ) {
        self.schemes = schemes
        self.makeTransport = makeTransport
    }

    /// `smtp://` and `smtps://`. Always available.
    public static let smtp = MailProvider(schemes: ["smtp", "smtps"]) { dsn, logger in
        try SMTPTransport(dsn: dsn, logger: logger)
    }

    /// `null://null`, which discards messages. Always available.
    public static let null = MailProvider(schemes: ["null"]) { _, _ in NullTransport() }
}
