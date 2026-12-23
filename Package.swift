// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
  name: "AsyncStreamExperiment",
  platforms: [
    .macOS(.v27)
  ],
  products: [
    .library(
      name: "AsyncStreamExperiment",
      targets: ["AsyncStreamExperiment"]
    )
  ],
  dependencies: [
    .package(
      url: "https://github.com/apple/swift-collections.git",
      .upToNextMajor(from: "1.7.0")
    )
  ],
  targets: [
    .target(
      name: "AsyncStreamExperiment",
      dependencies: [
        .product(name: "Collections", package: "swift-collections")
      ],
      swiftSettings: [
        .strictMemorySafety()
      ]
    ),
    .testTarget(
      name: "AsyncStreamExperimentTests",
      dependencies: ["AsyncStreamExperiment"]
    )
  ]
)
