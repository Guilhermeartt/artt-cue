// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "PlayerDeEspetaculo",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "PlayerDeEspetaculo", targets: ["PlayerDeEspetaculo"]),
    ],
    targets: [
        // Domínio, tempo, ganho, mixer, importação SESX e armazenamento. Sem interface.
        .target(name: "PlayerCore", swiftSettings: v5),
        // Aplicativo macOS (SwiftUI + AppKit na timeline, AVAudioEngine no áudio).
        .executableTarget(name: "PlayerDeEspetaculo", dependencies: ["PlayerCore"], swiftSettings: v5),
        // Verificações automáticas do núcleo (o toolchain sem Xcode não traz XCTest nem Testing).
        .executableTarget(name: "PlayerChecks", dependencies: ["PlayerCore"], swiftSettings: v5),
    ]
)
