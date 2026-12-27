import Foundation

/// The repo checkout these guards read. They scan `macos/` as files and need no
/// app build, which is why they live here: CI runs `swift test`, but only
/// compiles the app's tests.
let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // RepoGuardTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // cli
    .deletingLastPathComponent()
