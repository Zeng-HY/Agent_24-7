// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "MacCore", products: [.library(name: "MacCore", targets: ["MacCore"])],
                      targets: [.target(name: "MacCore"), .testTarget(name: "MacCoreTests", dependencies: ["MacCore"])])
