import XCTest
@testable import LogCore

final class LabExportPacketTests: XCTestCase {
    func testBuildsLogLabsV1PacketWithCitationsAndNoRawFiles() throws {
        let snap = LabStore.demoSnapshot()
        let packet = LabOpenBotPacket.make(from: snap, outOfRangeOnly: false, exportedOn: "2026-12-15")
        XCTAssertEqual(packet.format, "log.labs.v1")
        XCTAssertEqual(packet.readings.count, snap.readings.count)

        let ldl = packet.readings.first { $0.loinc == "13457-7" && $0.day == "2026-09-18" }
        XCTAssertEqual(ldl?.source, "LabCorp")
        XCTAssertEqual(ldl?.page, 1)

        let flagged = LabOpenBotPacket.make(from: snap, outOfRangeOnly: true, exportedOn: "2026-12-15")
        XCTAssertFalse(flagged.readings.isEmpty)
        XCTAssertTrue(flagged.readings.allSatisfy { $0.status == "high" || $0.status == "low" })

        let json = packet.jsonString()
        XCTAssertTrue(json.contains("\"format\" : \"log.labs.v1\""))
        XCTAssertFalse(json.contains("relativeFilePath"))
    }
}
