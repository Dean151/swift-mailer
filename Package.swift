// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let asyncHTTPClient: Target.Dependency = .product(name: "AsyncHTTPClient", package: "async-http-client")
let smtp: Target.Dependency = .product(name: "SMTP", package: "swift-smtp")
let logging: Target.Dependency = .product(name: "Logging", package: "swift-log")
let tracing: Target.Dependency = .product(name: "Tracing", package: "swift-distributed-tracing")

let package = Package(
    name: "swift-mailer",
    platforms: [
        // Same floor as swift-smtp. Linux is unaffected by this declaration.
        .macOS(.v13),
        .iOS(.v16),
        .tvOS(.v16),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "Mailer", targets: ["Mailer"]),
        .library(name: "MailerSES", targets: ["MailerSES"]),
        .library(name: "MailerPostmark", targets: ["MailerPostmark"]),
        .library(name: "MailerResend", targets: ["MailerResend"]),
        .library(name: "MailerMailgun", targets: ["MailerMailgun"]),
        .library(name: "MailerBrevo", targets: ["MailerBrevo"]),
        .library(name: "MailerMailjet", targets: ["MailerMailjet"]),
        .library(name: "MailerSendGrid", targets: ["MailerSendGrid"]),
        .library(name: "MailerScaleway", targets: ["MailerScaleway"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Dean151/swift-smtp.git", from: "0.1.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        .package(url: "https://github.com/apple/swift-distributed-tracing.git", from: "1.3.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.29.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.26.0"),
    ],
    targets: [
        .target(
            name: "Mailer",
            dependencies: [
                logging,
                tracing,
                .product(name: "MIME", package: "swift-smtp"),
                smtp,
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),
        // Shared by the HTTP providers. Not a product: everything in it is `package`.
        .target(name: "MailerHTTP", dependencies: ["Mailer", asyncHTTPClient]),
        .target(
            name: "MailerSES",
            dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp, .product(name: "Crypto", package: "swift-crypto")]
        ),
        .target(name: "MailerPostmark", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerResend", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerMailgun", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerBrevo", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerMailjet", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerSendGrid", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .target(name: "MailerScaleway", dependencies: ["Mailer", "MailerHTTP", asyncHTTPClient, smtp]),
        .executableTarget(
            name: "MailerDemo",
            dependencies: [
                "Mailer", "MailerSES", "MailerPostmark", "MailerResend", "MailerMailgun", "MailerBrevo",
                "MailerMailjet", "MailerSendGrid", "MailerScaleway", logging,
            ],
            path: "Demo/MailerDemo"
        ),
        .testTarget(
            name: "MailerTests",
            dependencies: [
                "Mailer",
                tracing,
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
            ]
        ),
        .testTarget(
            name: "MailerProvidersTests",
            dependencies: [
                "MailerSES", "MailerPostmark", "MailerResend", "MailerMailgun", "MailerBrevo",
                "MailerMailjet", "MailerSendGrid", "MailerScaleway", "MailerHTTP",
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
