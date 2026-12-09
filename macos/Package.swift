// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WetShaveJournal",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "WetShaveJournal", targets: ["WetShaveJournal"]),
        .executable(name: "WetShaveJournalUpdater", targets: ["WetShaveJournalUpdater"])
    ],
    targets: [
        .executableTarget(
            name: "WetShaveJournal",
            path: "Sources/WetShaveJournal",
            resources: [.copy("Resources/sotd_placeholder.png")]
        ),
        .executableTarget(
            name: "WetShaveJournalUpdater",
            path: "Sources/WetShaveJournalUpdater"
        ),
        .testTarget(
            name: "WetShaveJournalTests",
            dependencies: ["WetShaveJournal"],
            path: "Tests/WetShaveJournalTests"
        )
    ]
)
