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
    // Everything that talks to macOS about sound and MIDI.
    .target(name: "MacAudio", dependencies: ["CatcherCore", "CaptureFIFO"]),
    // The window.
    .executableTarget(name: "SampleCatcher", dependencies: ["CatcherCore", "MacAudio"]),
    // For the tests on GitHub's Macs, not part of the app: a stand-in for FL Studio,
    // a tool that measures taps, and one that uses the app's window like a person would.
    .target(name: "TestSound", path: "Tools/TestSound"),
    .executableTarget(name: "TestDAW", dependencies: ["TestSound"], path: "Tools/TestDAW"),
    .executableTarget(name: "TapProbe", dependencies: ["MacAudio", "CaptureFIFO", "TestSound"], path: "Tools/TapProbe"),
    .executableTarget(name: "WindowProbe", dependencies: ["MacAudio"], path: "Tools/WindowProbe"),
]
#endif

let package = Package(
    name: "SampleCatcher",
    platforms: [.macOS("14.2")],   // the first version that can record a single app
    targets: targets,
    swiftLanguageVersions: [.v5]
)
