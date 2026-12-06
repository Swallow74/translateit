// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "TranslateIt",
  platforms: [.macOS("26.4")],
  targets: [.executableTarget(name: "TranslateIt", path: "Sources/TranslateIt")],
  swiftLanguageModes: [.v5]
)
