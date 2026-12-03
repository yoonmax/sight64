// swift-tools-version: 6.0
//
// sight64 — core libraries, macOS developer tools and tests.
//
// The iOS app target (ios/project.yml) links Sight64Core and Sight64UI from this
// package. Everything here also builds for macOS so the chess rules, vision
// pipeline, Stockfish bridge and UI can be compiled and tested with
// `swift build` / `swift test` without Xcode or an iPhone.

import PackageDescription

let stockfishDefines: [CXXSetting] = [
    .define("NDEBUG"),
    .define("IS_64BIT"),
    .define("USE_POPCNT"),
    .define("USE_NEON", to: "8"),
    // The 98 MB NNUE network ships as a separate resource instead of being
    // embedded with incbin; the bridge points Stockfish at its directory.
    .define("NNUE_EMBEDDING_OFF"),
    .headerSearchPath("stockfish/src"),
    .unsafeFlags(["-O3", "-fno-exceptions", "-Wno-everything"]),
]

let package = Package(
    name: "sight64",
    platforms: [.iOS("17.2"), .macOS(.v14)],
    products: [
        .library(name: "Sight64Core", targets: ["Sight64Core"]),
        .library(name: "Sight64UI", targets: ["Sight64UI"]),
        .executable(name: "sight64-bench", targets: ["sight64-bench"]),
        .executable(name: "sight64-mac", targets: ["Sight64Mac"]),
    ],
    targets: [
        // Official Stockfish 19 source (unmodified) plus a small C bridge.
        .target(
            name: "CStockfish",
            path: "engine/CStockfish",
            exclude: [
                "stockfish/src/main.cpp",
                "stockfish/src/Makefile",
                "stockfish/src/universal",
                "stockfish/src/incbin",
                "stockfish/scripts",
                "stockfish/tests",
                "stockfish/AUTHORS",
                "stockfish/CITATION.cff",
                "stockfish/CONTRIBUTING.md",
                "stockfish/Copying.txt",
                "stockfish/README.md",
                "stockfish/Top CPU Contributors.txt",
            ],
            sources: ["bridge", "stockfish/src"],
            publicHeadersPath: "include",
            cxxSettings: stockfishDefines,
            linkerSettings: [.linkedLibrary("c++")]
        ),
        .target(
            name: "Sight64Core",
            dependencies: ["CStockfish"],
            path: "ios/Sight64/Core",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "Sight64UI",
            dependencies: ["Sight64Core"],
            path: "ios/Sight64/UI",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "sight64-bench",
            dependencies: ["Sight64Core"],
            path: "tools/sight64-bench",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "Sight64Mac",
            dependencies: ["Sight64Core", "Sight64UI"],
            path: "tools/Sight64Mac",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "Sight64Tests",
            dependencies: ["Sight64Core", "Sight64UI"],
            path: "ios/Sight64Tests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
