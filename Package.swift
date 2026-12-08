// swift-tools-version:6.0
import PackageDescription

// Versão para macOS 13 (Ventura): ARTT_CUE_MACOS13=1 (o build_app.sh faz isso com o argumento
// "macos13"). Ela troca o `Atomic` do macOS 15 por um equivalente próprio (CAtomicShim). Sem a
// variável, o pacote é o de sempre, para macOS 15 ou mais novo.
let macOS13 = Context.environment["ARTT_CUE_MACOS13"] != nil

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)] + (macOS13 ? [.define("ARTT_MACOS13")] : [])

let package = Package(
    name: "PlayerDeEspetaculo",
    platforms: [macOS13 ? .macOS(.v13) : .macOS(.v15)],
    products: [
        .executable(name: "PlayerDeEspetaculo", targets: ["PlayerDeEspetaculo"]),
    ],
    targets: [
        // Domínio, tempo, ganho, mixer, importação SESX e armazenamento. Sem interface.
        .target(name: "PlayerCore", dependencies: macOS13 ? ["CAtomicShim"] : [], swiftSettings: v5),
        // Aplicativo macOS (SwiftUI + AppKit na timeline, AVAudioEngine no áudio).
        .executableTarget(name: "PlayerDeEspetaculo", dependencies: ["PlayerCore"], swiftSettings: v5),
        // Verificações automáticas do núcleo (o toolchain sem Xcode não traz XCTest nem Testing).
        .executableTarget(name: "PlayerChecks", dependencies: ["PlayerCore"], swiftSettings: v5),
    ] + (macOS13 ? [
        // Atômicos sem trava para a versão macOS 13 (o Synchronization.Atomic é do macOS 15).
        .target(name: "CAtomicShim"),
    ] : [])
)
