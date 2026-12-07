// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceInput",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "VoiceInput",
            path: "Sources/VoiceInput",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-F", "Vendor"]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F", "Vendor",
                    "-framework", "whisper",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks",
                ])
            ]
        )
    ]
)
