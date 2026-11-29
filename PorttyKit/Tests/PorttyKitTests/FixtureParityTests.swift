import Foundation
import Testing

// T-01-07: v2.0.0 and v2.0.1 differ only in internal/desktop/unlock.go timing (see Fixtures/README.md),
// so every vendored file must be byte-identical across the two tag directories.

@Suite("FixtureParityTests")
struct FixtureParityTests {
    @Test(arguments: Fixtures.vendoredFiles)
    func vendoredFileIsByteIdenticalAcrossTags(file: String) throws {
        let old = try Fixtures.data("mac-v2.0.0", file)
        let new = try Fixtures.data("mac-v2.0.1", file)
        #expect(!old.isEmpty)
        #expect(old == new)
    }
}
