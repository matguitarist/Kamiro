// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kamiro",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Sparkle updates, the language picker and window behavior, shared by my Mac apps. Brings Sparkle.
        .package(url: "https://github.com/matguitarist/AppShellKit", from: "0.5.0"),
        // The Log page's viewer, shared by my Mac apps.
        .package(url: "https://github.com/matguitarist/LogKit", from: "0.8.0"),
        // Runs ffmpeg, cwebp, ImageMagick, smbutil and the like, shared by my Mac apps.
        .package(url: "https://github.com/matguitarist/ProcessKit", from: "0.5.0"),
        // Compress and Extract: zips checked for Zip Slip and made beside their target.
        .package(url: "https://github.com/matguitarist/ArchiveKit", from: "0.4.0"),
        // Folder sizes, cloned copies, and symlink resolution.
        .package(url: "https://github.com/matguitarist/FileKit", from: "0.5.0"),
        // The self-test's and snapshots' plumbing: the /tmp guard, PASS and FAIL lines, captures.
        .package(url: "https://github.com/matguitarist/AppTestKit", from: "0.4.0"),
    ],
    targets: [
        // File logic with no SwiftUI (paths, names, transfers), so tests run without the app.
        .target(name: "KamiroKit", dependencies: [.product(name: "LogKit", package: "LogKit"),
                                                 .product(name: "ProcessKit", package: "ProcessKit"),
                                                 .product(name: "ArchiveKit", package: "ArchiveKit"),
                                                 .product(name: "FileKit", package: "FileKit")]),
        .executableTarget(
            name: "Kamiro",
            dependencies: ["KamiroKit", .product(name: "AppShellDesign", package: "AppShellKit"),
                           .product(name: "AppShellUpdates", package: "AppShellKit"),
                           .product(name: "LogKitUI", package: "LogKit"), .product(name: "ProcessKit", package: "ProcessKit"),
                           .product(name: "AppTestKit", package: "AppTestKit")],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: [.defaultIsolation(MainActor.self)],
            // Sparkle.framework sits in Contents/Frameworks (build.sh copies it).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "KamiroKitTests", dependencies: ["KamiroKit", .product(name: "ProcessKit", package: "ProcessKit")]),
    ]
)
