// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "fluxdo_webview",
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [.library(name: "fluxdo-webview", targets: ["fluxdo_webview"])],
  dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
  targets: [
    .target(
      name: "fluxdo_webview",
      dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")],
      linkerSettings: [
        .linkedFramework("WebKit"), .linkedFramework("Network"), .linkedFramework("Security"),
      ])
  ]
)
