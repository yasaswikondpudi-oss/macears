// swift-tools-version:5.10
import PackageDescription

var targets: [Target] = [
    // Lock-free hand-off from the real-time audio thread. In C because nothing
    // on that thread may allocate memory, take a lock or enter the Swift runtime.
    .target(
        name: "CaptureFIFO",
        linkerSettings: [.linkedFramework("CoreAudio", .when(platforms: [.macOS]))]
    ),
    // Everything that decides what a sample is. No Mac-only code, so it is tested on its own.
    .target(name: "CatcherCore", dependencies: ["CaptureFIFO"]),
    .testTarget(name: "CatcherCoreTests", dependencies: ["CatcherCore", "CaptureFIFO"]),
]

#if os(macOS)
targets += [
    .executableTarget(name: "SampleCatcher", dependencies: ["CatcherCore", "CaptureFIFO"]),
    // Stands in for FL Studio in the end-to-end test on GitHub's Macs. Not part of the app.
    .executableTarget(name: "TestDAW", path: "Tools/TestDAW"),
    .executableTarget(name: "TapProbe", dependencies: ["CaptureFIFO"], path: "Tools/TapProbe"),
]
#endif

let package = Package(
    name: "SampleCatcher",
    platforms: [.macOS("14.2")],   // the first version that can record a single app
    targets: targets,
    swiftLanguageVersions: [.v5]
)
