// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SpaType",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SpaTypeCore", targets: ["SpaTypeCore"]),
    ],
    targets: [
        // Platform-independent engine: keystrokes -> candidates per input source -> verdict.
        .target(name: "SpaTypeCore"),
        .testTarget(name: "SpaTypeCoreTests", dependencies: ["SpaTypeCore"]),
    ]
)

// Each OS only sees its own app, so building on one never touches the other's sources.
#if os(macOS)
package.products.append(.executable(name: "SpaType", targets: ["SpaType"]))
package.targets.append(
    // macOS menu bar agent: event tap, input sources, caret overlay, correction.
    .executableTarget(
        name: "SpaType",
        dependencies: ["SpaTypeCore"],
        linkerSettings: [
            .linkedFramework("AppKit"),
            .linkedFramework("Carbon"),
            .linkedFramework("ApplicationServices"),
            .linkedFramework("NaturalLanguage"),
        ]
    )
)
#elseif os(Windows)
package.products.append(.executable(name: "SpaTypeWin", targets: ["SpaTypeWin"]))
package.targets.append(
    // Windows tray app (beta): keyboard hook, IME 한/영 mode, caret panel, delete → type → 한/영.
    .executableTarget(
        name: "SpaTypeWin",
        dependencies: ["SpaTypeCore"],
        linkerSettings: [
            .linkedLibrary("user32"), .linkedLibrary("gdi32"), .linkedLibrary("shell32"),
            .linkedLibrary("ole32"), .linkedLibrary("advapi32"), .linkedLibrary("dwmapi"),
            // A GUI app: no console window. Swift still starts at main.
            .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"]),
        ]
    )
)
#endif
