import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class CloudDistributionAndVaultTests: XCTestCase {
    func testAppStoreConnectAPIParsersHandleAppBuildStatesAndDuplicateUDID() {
        let appJSON = #"{"data":[{"id":"6449999999","type":"apps"}]}"#.data(using: .utf8)!
        XCTAssertEqual(AppStoreConnectAPIService.parseAppIDJSON(appJSON), "6449999999")

        let validBuildJSON = """
        {"data":[{"id":"build-uuid-1","type":"builds","attributes":{"version":"120","processingState":"VALID"}}]}
        """.data(using: .utf8)!
        let lookup = AppStoreConnectAPIService.parseBuildStateJSON(validBuildJSON)
        XCTAssertEqual(lookup?.buildID, "build-uuid-1")
        XCTAssertEqual(lookup?.processingState, .valid)
        XCTAssertTrue(lookup?.processingState.isTerminal == true)

        let procJSON = """
        {"data":[{"id":"build-uuid-2","type":"builds","attributes":{"version":"121","processingState":"PROCESSING"}}]}
        """.data(using: .utf8)!
        XCTAssertEqual(AppStoreConnectAPIService.parseBuildStateJSON(procJSON)?.processingState, .processing)

        let dupUDIDJSON = #"{"errors":[{"detail":"A device with number '00008130-001122334455667E' already exists on this team."}]}"#.data(using: .utf8)!
        let reg = AppStoreConnectAPIService.parseDeviceRegistrationResponse(data: dupUDIDJSON, statusCode: 409, udid: "00008130-001122334455667E")
        XCTAssertTrue(reg.succeeded)
        XCTAssertTrue(reg.message.contains("已存在"))
    }

    func testTeamSigningVaultAES256GCMRoundTripAndWrongPassphraseRejection() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vault-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeProfile = tmp.appendingPathComponent("demo.mobileprovision")
        let fakeP12 = tmp.appendingPathComponent("team.p12")
        try Data("fake-profile-payload".utf8).write(to: fakeProfile)
        try Data("fake-p12-payload".utf8).write(to: fakeP12)

        let vaultURL = tmp.appendingPathComponent("team.ipabuilder-vault")
        let count = try TeamSigningVaultService.exportVault(
            profilePaths: [fakeProfile.path],
            p12Paths: [fakeP12.path],
            passphrase: "StrongTeamPass#2026",
            note: "QA Team Vault",
            destinationURL: vaultURL
        )
        XCTAssertEqual(count, 2)

        // Ensure ciphertext on disk does NOT contain plaintext
        let diskString = String(data: try Data(contentsOf: vaultURL), encoding: .utf8) ?? ""
        XCTAssertFalse(diskString.contains("fake-profile-payload"))

        // Decrypt with right passphrase succeeds
        let decrypted = try TeamSigningVaultService.decryptVault(at: vaultURL, passphrase: "StrongTeamPass#2026")
        XCTAssertEqual(decrypted.note, "QA Team Vault")
        XCTAssertEqual(decrypted.items.count, 2)

        // Decrypt with wrong passphrase MUST fail
        XCTAssertThrowsError(try TeamSigningVaultService.decryptVault(at: vaultURL, passphrase: "WrongPassword"))
    }

    @MainActor
    func testTeamSigningVaultSheetRendersCleanly() {
        let store = AppStore(inMemoryOnly: true)
        let host = NSHostingView(rootView: TeamSigningVaultSheet(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 420)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
    }
}
