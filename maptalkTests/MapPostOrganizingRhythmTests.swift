#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import maptalk

@MainActor
struct MapPostOrganizingRhythmTests {
    @Test func entriesKeepTheirOwnSubtleRhythmWhenTheGridRedraws() throws {
        let ids = try (0..<24).map { index in
            try #require(UUID(uuidString: String(format: "F010ABCD-DEF0-4000-8000-%012X", index)))
        }
        let rhythms = ids.map { MapPostOrganizingRhythm(id: $0) }
        let reordered = ids.reversed().map { MapPostOrganizingRhythm(id: $0) }
        #expect(rhythms.elementsEqual(reordered.reversed()))
        #expect(Set(rhythms.map { $0.signedTilt > 0 }).count == 2)
        #expect(Set(rhythms.map(\.halfCycle)).count > 2)
        #expect(Set(rhythms.map(\.startDelay)).count > 1)
        #expect(rhythms.allSatisfy { abs($0.signedTilt) < 1.5 && $0.startDelay < 0.08 })
    }
}
#endif
