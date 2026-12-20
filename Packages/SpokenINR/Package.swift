// swift-tools-version: 5.9
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "SpokenINR",
    products: [.library(name: "SpokenINR", targets: ["SpokenINR"])],
    targets: [
        .target(name: "SpokenINR"),
        .testTarget(name: "SpokenINRTests", dependencies: ["SpokenINR"])
    ]
)
