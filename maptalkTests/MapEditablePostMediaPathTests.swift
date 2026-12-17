#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import maptalk

struct MapEditablePostMediaPathTests {
    private let name = "3F218EDC-E117-46C9-8E26-019B44796D19.jpg"
    private let current = URL(fileURLWithPath: "/current/Library/Application Support/MapEditablePostPreviewMedia", isDirectory: true)

    @Test
    func oldContainerImageRebindsToTheExactExistingImportedFile() {
        let old = URL(fileURLWithPath: "/old/Library/Application Support/MapEditablePostPreviewMedia/\(name)")
        let expected = current.appendingPathComponent(name)
        #expect(MapEditablePostMediaPaths.recoveredURL(old, in: current, fileExists: { $0 == expected }) == expected)
    }

    @Test
    func bothOriginalVideoAndPosterCanRecoverWithoutChangingTheirFilenames() {
        for extensionName in ["mov", "mp4", "jpg"] {
            let old = URL(fileURLWithPath: "/old/Library/Application Support/MapEditablePostPreviewMedia")
                .appendingPathComponent("FA81C882-4FC2-49B5-A342-F22E8378B512").appendingPathExtension(extensionName)
            let expected = current.appendingPathComponent(old.lastPathComponent)
            #expect(MapEditablePostMediaPaths.recoveredURL(old, in: current, fileExists: { $0 == expected }) == expected)
        }
    }

    @Test
    func missingReplacementAndStillExistingOriginalArePreserved() {
        let old = URL(fileURLWithPath: "/old/Library/Application Support/MapEditablePostPreviewMedia/\(name)")
        #expect(MapEditablePostMediaPaths.recoveredURL(old, in: current, fileExists: { _ in false }) == old)
        #expect(MapEditablePostMediaPaths.recoveredURL(old, in: current, fileExists: { _ in true }) == old)
    }

    @Test
    func unrelatedLocalPathsAndRemoteMediaAreNeverReplaced() {
        for value in [
            "https://example.com/\(name)",
            "file:///old/Library/Application%20Support/RealArchive/\(name)",
            "file:///old/Library/Application%20Support/MapEditablePostPreviewMedia/not-a-generated-id.jpg"
        ] {
            let original = URL(string: value)!
            #expect(MapEditablePostMediaPaths.recoveredURL(original, in: current,
                fileExists: { _ in Issue.record("Unrelated paths should not access the filesystem"); return true }) == original)
        }
    }
}
#endif
