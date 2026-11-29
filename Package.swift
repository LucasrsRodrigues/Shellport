// swift-tools-version: 6.0
import PackageDescription

// Camadas (dependência só para baixo):
//   App/ (projeto Xcode, @main) → AppUI (SwiftUI) → Core → SSHKit / Storage
//   AppUI → DesignSystem (tokens e componentes do Figma)
// A interface não conhece Citadel nem Keychain; o núcleo não conhece SwiftUI.
let package = Package(
    name: "SSHClient",
    // Citadel.withPTY exige macOS 15 (achado da Fase 0).
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AppUI", targets: ["AppUI"]),
        .library(name: "SSHKit", targets: ["SSHKit"]),
        .library(name: "Core", targets: ["Core"]),
        .library(name: "Storage", targets: ["Storage"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "TerminalKit", targets: ["TerminalKit"]),
    ],
    dependencies: [
        // Forks locais com ssh-agent e rsa-sha2 (ver Vendor/FORK.md).
        .package(path: "Vendor/Citadel"),
        .package(path: "Vendor/swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        .target(name: "SSHKit", dependencies: [
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        .target(name: "Storage"),
        .target(name: "Core", dependencies: ["SSHKit", "Storage"]),
        .target(name: "DesignSystem"),
        // Emulador de terminal (SwiftTerm) com o tema do Figma. Só AppKit/SwiftUI, sem SSH.
        .target(name: "TerminalKit", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]),
        // Telas e navegação (SwiftUI). O app (projeto Xcode em App/, gerado pelo XcodeGen) só tem o @main.
        .target(name: "AppUI", dependencies: ["Core", "Storage", "DesignSystem", "TerminalKit"]),
        // Ferramenta de desenvolvimento: renderiza telas em PNG (claro/escuro) para conferir com o Figma.
        // Ferramenta de desenvolvimento: gera o ícone do app e o banner do README.
        .executableTarget(name: "Brand", dependencies: ["DesignSystem"]),
        .executableTarget(name: "Snapshots", dependencies: ["AppUI", "Storage", "DesignSystem", "Core", "SSHKit"]),
        .testTarget(name: "SSHKitTests", dependencies: [
            "SSHKit",
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "NIOCore", package: "swift-nio"),
        ]),
        .testTarget(name: "StorageTests", dependencies: ["Storage"]),
        .testTarget(name: "CoreTests", dependencies: ["Core", "Storage", "SSHKit"]),
        .testTarget(name: "AppUITests", dependencies: ["AppUI"]),
    ]
)
