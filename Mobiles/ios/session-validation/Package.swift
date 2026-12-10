// swift-tools-version:6.2
import PackageDescription

let package = Package(
  name: "Session99Probe",
  platforms: [.macOS(.v13)],
  dependencies: [
    .package(path: "../grafana-opentelemetry-ios"),
    .package(url: "https://github.com/open-telemetry/opentelemetry-swift.git",
             exact: "3.0.0")
  ],
  targets: [.executableTarget(name: "Session99Probe", dependencies: [
    .product(name: "GrafanaOpenTelemetryIOS", package: "grafana-opentelemetry-ios"),
    .product(name: "Sessions", package: "opentelemetry-swift")
  ])]
)
