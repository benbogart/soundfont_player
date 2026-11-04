// swift-tools-version: 6.0
import PackageDescription

// SoundFontKit: everything shared between the container app and the AUv3
// extension. Wraps Brad Howes' MIT-licensed SF2Lib (C++) via Swift C++ interop.
let package = Package(
  name: "SoundFontKit",
  platforms: [.iOS(.v17)],
  products: [
    .library(name: "SoundFontKit", targets: ["SoundFontKit"])
  ],
  dependencies: [
    // Pinned to the version SoundFontsPlus ships with; bump deliberately.
    .package(url: "https://github.com/bradhowes/SF2Lib", exact: "8.14.5")
  ],
  targets: [
    // Plain C++ chorus + reverb kernel for the engine's send buses (MIT).
    .target(
      name: "SoundFontDSP",
      path: "Sources/SoundFontDSP",
      cxxSettings: [.unsafeFlags(["-O3"], .when(configuration: .release))]
    ),
    .target(
      name: "SoundFontKit",
      dependencies: [
        .product(name: "Engine", package: "SF2Lib"),
        "SoundFontDSP"
      ],
      swiftSettings: [
        .interoperabilityMode(.Cxx),
        // Swift 5 language mode for now: AUAudioUnit's KVO/threading model fights
        // strict concurrency and the render path must stay allocation-free.
        // Revisit once the AU is stable.
        .swiftLanguageMode(.v5),
        .define("APPLICATION_EXTENSION_API_ONLY")
      ]
    ),
    .testTarget(
      name: "SoundFontKitTests",
      dependencies: ["SoundFontKit", "SoundFontDSP"],
      swiftSettings: [
        .interoperabilityMode(.Cxx),
        .swiftLanguageMode(.v5)
      ]
    )
  ],
  cxxLanguageStandard: .cxx2b
)
