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

@_exported import MIME

/// Something that can deliver an `Email`: an SMTP server, a provider's HTTP
/// API, or a group of other transports.
///
/// Conforming types map every failure onto ``MailerError``, so callers can
/// rely on ``MailerError/isTransient`` whatever the transport.
public protocol MailTransport: Sendable {
    /// Identifies the transport in errors and logs, such as `postmark+api`.
    /// Must not contain credentials.
    var name: String { get }

    /// Delivers a message, or throws without retrying.
    @discardableResult
    func send(_ email: Email) async throws(MailerError) -> SentMessage
}

/// The receipt of a message accepted by a transport.
///
/// Accepted does not mean delivered: bounces come later, through the
/// provider's webhooks or by e-mail.
public struct SentMessage: Sendable, Equatable {
    /// The name of the transport that accepted the message.
    public var transport: String
    /// The provider's identifier, to correlate with its webhooks. `nil`
    /// when the transport gives none, as with SMTP.
    public var id: String?

    public init(transport: String, id: String? = nil) {
        self.transport = transport
        self.id = id
    }
}
