// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Phase0",
    // Citadel.withPTY exige macOS 15 (achado da Fase 0).
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "probe", targets: ["probe"]),
        .executable(name: "TermLab", targets: ["TermLab"]),
    ],
    dependencies: [
        // SSHKit agora vive no pacote do app (../Sources/SSHKit).
        .package(path: ".."),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3"),
    ],
    targets: [
        .executableTarget(name: "probe", dependencies: [.product(name: "SSHKit", package: "ssh-client"), .product(name: "Crypto", package: "swift-crypto")]),
        .executableTarget(name: "TermLab", dependencies: [.product(name: "SSHKit", package: "ssh-client"), .product(name: "SwiftTerm", package: "SwiftTerm")]),
    ]
)
