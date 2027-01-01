// swift-tools-version: 6.0
import PackageDescription

let core: Target.Dependency = "HoursCore"
let sqlite: Target.Dependency = .product(name: "SQLiteReader", package: "swift-sqlite-reader")

let readers = ["GitReader", "SessionReaders", "NotesReaders", "FilesReader", "MacUsageReader"]
let services = readers + ["HoursEngine", "RuleDrafting", "HoursStore", "SyncClient"]
/// HoursApp holds the app's logic so it can be tested; WorkHoursApp holds only views.
let modules = services + ["HoursApp"]

func dependencies(_ name: String) -> [Target.Dependency] {
    switch name {
    case "SessionReaders": [core, sqlite]
    case "MacUsageReader": [core, sqlite, .product(name: "AppUsage", package: "swift-app-usage")]
    case "RuleDrafting": [core, "HoursEngine"]
    case "SyncClient": [core, "HoursStore"]
    case "HoursApp": [core] + services.map { .init(stringLiteral: $0) }
    default: [core]
    }
}

let package = Package(
    name: "work-hours",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "WorkHoursApp", targets: ["WorkHoursApp"]),
        .executable(name: "hoursctl", targets: ["hoursctl"]),
    ],
    dependencies: [
        .package(url: "https://github.com/arraypress/swift-app-usage.git", exact: "0.1.2"),
        .package(url: "https://github.com/arraypress/swift-sqlite-reader.git", exact: "0.2.0"),
    ],
    targets: [
        .target(name: "HoursCore"),
        .testTarget(name: "HoursCoreTests", dependencies: [core]),
        .executableTarget(name: "WorkHoursApp", dependencies: [core] + modules.map { .init(stringLiteral: $0) }),
        .executableTarget(name: "hoursctl", dependencies: [core] + modules.map { .init(stringLiteral: $0) }),
    ] + modules.flatMap { name -> [Target] in
        let testDependencies: [Target.Dependency] =
            name == "HoursApp" ? [core, .init(stringLiteral: name), "hoursctl"]
                               : [core, .init(stringLiteral: name)]
        return [.target(name: name, dependencies: dependencies(name)),
                .testTarget(name: name + "Tests", dependencies: testDependencies)]
    },
    swiftLanguageModes: [.v6]
)
