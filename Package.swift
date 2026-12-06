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
            // Common Controls 6: the settings window's buttons, check boxes and lists in the current Windows look.
            .unsafeFlags([
                "-Xlinker", "/MANIFEST:EMBED",
                "-Xlinker", "/MANIFESTDEPENDENCY:type='win32' name='Microsoft.Windows.Common-Controls' version='6.0.0.0' processorArchitecture='*' publicKeyToken='6595b64144ccf1df' language='*'",
            ]),
        ]
    )
)
#endif
