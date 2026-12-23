import Foundation
import Testing
@testable import BeyondSky

@Suite("Grid files")
struct GridFileTests {
    @Test func floatGridRoundTrips() throws {
        let values: [Float] = [0, 1.5, -2.25, 100, 3.14159, -0.001]
        let grid = try #require(GridFile.floats(width: 3, height: 2, values: values).value)
        let decoded = try #require(GridFile.decode(grid.encoded()).value)
        #expect(decoded == grid)
        #expect(decoded.floatValues().value == values)
    }

    @Test func byteGridRoundTrips() throws {
        let values: [UInt8] = (0..<24).map { UInt8($0 * 10) }
        let grid = try #require(GridFile.bytes(width: 3, height: 2, channels: 4, values: values).value)
        let decoded = try #require(GridFile.decode(grid.encoded()).value)
        #expect(decoded.byteValues().value == values)
        #expect(decoded.channels == 4)
    }

    @Test func wrongValueCountIsRejected() {
        #expect(GridFile.floats(width: 2, height: 2, values: [1, 2, 3]).error != nil)
    }

    @Test func damagedPayloadIsRejected() throws {
        let grid = try #require(GridFile.floats(width: 2, height: 2, values: [1, 2, 3, 4]).value)
        var data = grid.encoded()
        data[GridFile.headerSize + 2] ^= 0xFF
        #expect(GridFile.decode(data).error?.kind == .corruptData)
    }

    @Test func truncatedFileIsRejected() throws {
        let grid = try #require(GridFile.floats(width: 2, height: 2, values: [1, 2, 3, 4]).value)
        let data = grid.encoded().dropLast(3)
        #expect(GridFile.decode(Data(data)).error?.kind == .corruptData)
    }

    @Test func wrongMagicIsRejected() throws {
        let grid = try #require(GridFile.floats(width: 1, height: 1, values: [1]).value)
        var data = grid.encoded()
        data[0] = 0x58
        #expect(GridFile.decode(data).error?.kind == .corruptData)
    }

    @Test func newerVersionIsReportedAsUnsupported() throws {
        let grid = try #require(GridFile.floats(width: 1, height: 1, values: [1]).value)
        var data = grid.encoded()
        data[4] = 99
        #expect(GridFile.decode(data).error?.kind == .unsupported)
    }

    @Test func askingForTheWrongKindFails() throws {
        let grid = try #require(GridFile.bytes(width: 1, height: 1, values: [1]).value)
        #expect(grid.floatValues().error != nil)
    }
}
