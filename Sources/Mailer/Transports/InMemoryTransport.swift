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

import NIOConcurrencyHelpers

/// Keeps messages in memory instead of sending them, for tests.
///
/// ```swift
/// let outbox = InMemoryTransport()
/// try await Mailer(transport: outbox).send(email)
/// #expect(outbox.sent.first?.subject == "Facture")
/// ```
public final class InMemoryTransport: MailTransport {
    private struct State {
        var sent: [Email] = []
        var error: MailerError?
    }

    public let name: String
    private let state: NIOLockedValueBox<State>

    /// - Parameter error: See ``error``.
    public init(name: String = "in-memory", error: MailerError? = nil) {
        self.name = name
        self.state = NIOLockedValueBox(State(error: error))
    }

    /// The accepted messages, oldest first.
    public var sent: [Email] {
        state.withLockedValue { $0.sent }
    }

    /// When set, every message is refused with this error.
    public var error: MailerError? {
        get { state.withLockedValue { $0.error } }
        set { state.withLockedValue { $0.error = newValue } }
    }

    /// Forgets the messages accepted so far.
    public func removeAll() {
        state.withLockedValue { $0.sent = [] }
    }

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        let error = state.withLockedValue { state in
            if state.error == nil {
                state.sent.append(email)
            }
            return state.error
        }
        if let error {
            throw error
        }
        return SentMessage(transport: name)
    }
}

/// Accepts every message and discards it. This is what `null://null` gives.
public struct NullTransport: MailTransport {
    public let name = "null"

    public init() {}

    @discardableResult
    public func send(_ email: Email) async throws(MailerError) -> SentMessage {
        SentMessage(transport: name)
    }
}
