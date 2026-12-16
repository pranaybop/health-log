import XCTest
@testable import LogCore

final class ProvisioningEntitlementsTests: XCTestCase {
    func testParsesFeatherWildcardProfileWithKeychainAccessGroup() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key>
                <string>ABC123XYZ.*</string>
                <key>com.apple.developer.team-identifier</key>
                <string>ABC123XYZ</string>
                <key>keychain-access-groups</key>
                <array>
                    <string>ABC123XYZ.*</string>
                </array>
            </dict>
        </dict>
        </plist>
        """
        var cmsWrapped = Data([0x30, 0x82, 0x01, 0x00])
        cmsWrapped.append(Data(xml.utf8))
        cmsWrapped.append(Data([0x31, 0x00, 0x00]))

        let parsed = try XCTUnwrap(ProvisioningEntitlements.parse(cmsWrapped))
        XCTAssertEqual(parsed.appGroups, [])
        XCTAssertEqual(parsed.teamIdentifier, "ABC123XYZ")
        XCTAssertEqual(parsed.applicationIdentifier, "ABC123XYZ.*")
        XCTAssertEqual(parsed.candidateAppGroups(), ["group.com.pranaybop.log"])
        XCTAssertEqual(
            parsed.candidateKeychainAccessGroups(),
            ["ABC123XYZ.com.pranaybop.log.widget"]
        )
    }

    func testParsesRewrittenAppGroupAndInfoPlistFallback() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key>
                <string>TEAM987654.com.pranaybop.log</string>
                <key>com.apple.security.application-groups</key>
                <array>
                    <string>group.com.pranaybop.log.TEAM987654</string>
                </array>
                <key>keychain-access-groups</key>
                <array>
                    <string>TEAM987654.com.pranaybop.log</string>
                    <string>TEAM987654.com.pranaybop.log.LogWidgets</string>
                </array>
            </dict>
        </dict>
        </plist>
        """

        let parsed = try XCTUnwrap(ProvisioningEntitlements.parse(Data(xml.utf8)))
        XCTAssertEqual(parsed.teamIdentifier, "TEAM987654")
        XCTAssertEqual(
            parsed.candidateAppGroups(infoPlistGroups: ["group.alt.log"]),
            ["group.com.pranaybop.log.TEAM987654", "group.alt.log", "group.com.pranaybop.log"]
        )
        XCTAssertEqual(
            parsed.candidateKeychainAccessGroups(),
            ["TEAM987654.com.pranaybop.log", "TEAM987654.com.pranaybop.log.widget"]
        )
    }

    func testReturnsNilOnInvalidData() {
        XCTAssertNil(ProvisioningEntitlements.parse(Data("not a provisioning profile".utf8)))
        XCTAssertNil(ProvisioningEntitlements.parse(Data()))
    }
}
