import CryptoKit
import XCTest
@testable import SmartAuto

/// What the app takes from Supabase for the handlebar installer: signed zt_keyd profile files and
/// the model list.
final class DashConfigTests: XCTestCase {
    private func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index ..< next], radix: 16)!)
            index = next
        }
        return data
    }

    /// RFC 8032 test 2, which tools/zt_keyd/sign_profiles.py checks itself against on every run.
    func testCryptoKitAgreesWithTheSigner() throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation:
            hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"))
        let signature = hex("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
            + "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        XCTAssertTrue(key.isValidSignature(signature, for: hex("72")))
        XCTAssertFalse(key.isValidSignature(signature, for: hex("73")))
    }

    /// The file the app carries, signed by sign_profiles.py, checks out with the key in the app.
    func testTheAppsProfileFileIsSigned() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "zt_keyd", withExtension: "prof", subdirectory: "ztkeyd"))
        let profiles = try XCTUnwrap(DashConfig.verified(try Data(contentsOf: url)))
        XCTAssertGreaterThanOrEqual(profiles.set, 1)
        XCTAssertGreaterThanOrEqual(DashConfig.profiles?.set ?? 0, profiles.set)
    }

    private func signed(_ body: String, with key: Curve25519.Signing.PrivateKey) throws -> Data {
        let body = Data(body.utf8)
        return body + Data("SIG \(try key.signature(for: body).base64EncodedString())\n".utf8)
    }

    func testOnlyAGoodSignatureCounts() throws {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let file = try signed("ZTPROF 1 7\n# test\nEND 0\n", with: key)

        XCTAssertEqual(DashConfig.verified(file, key: publicKey), DashConfig.Profiles(set: 7, file: file))
        XCTAssertEqual(DashConfig.verified(file + Data("\n".utf8), key: publicKey)?.set, 7)
        XCTAssertNil(DashConfig.verified(file), "signed with another key")

        var changed = file
        changed[9] = UInt8(ascii: "8")   // ZTPROF 1 8
        XCTAssertNil(DashConfig.verified(changed, key: publicKey))
        XCTAssertNil(DashConfig.verified(Data("ZTPROF 1 7\n# test\nEND 0\n".utf8), key: publicKey), "no signature")
        XCTAssertNil(DashConfig.verified(file + Data("P extra\n".utf8), key: publicKey), "a line after the signature")
        XCTAssertNil(DashConfig.verified(Data(), key: publicKey))
    }

    func testOnlyFormatOneWithASetCounts() throws {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        for body in ["ZTPROF 2 7\nEND 0\n", "ZTPROF 1 0\nEND 0\n", "ZTPROF 1\nEND 0\n", "P x\nEND 0\n"] {
            XCTAssertNil(DashConfig.verified(try signed(body, with: key), key: publicKey), body)
        }
    }

    /// The words in dash_models (supabase/dash_config.sql) are the app's.
    func testModelRowsFromSupabase() throws {
        let json = #"""
        [{"id":"368G","status":"works","pad":"modSet"},
         {"id":"500X","status":"trial","pad":"joystick"},
         {"id":"NEW","status":"someday","pad":"wheel"},
         {"id":"368G","status":"closed","pad":"modSet"},
         {"id":" ","status":"works","pad":"modSet"}]
        """#
        let rows = try JSONDecoder().decode([DashConfig.ModelRow].self, from: Data(json.utf8))
        XCTAssertEqual(DashConfig.modelList(from: rows), [
            DashModel(id: "368G", status: .works, pad: .modSet),
            DashModel(id: "500X", status: .trial, pad: .joystick),
            DashModel(id: "NEW", status: .unknown, pad: .modSet),
        ])
        for word in ["works", "trial", "closed", "unknown"] { XCTAssertNotNil(DashModel.Status(rawValue: word)) }
        for word in ["modSet", "joystick"] { XCTAssertNotNil(DashModel.Pad(rawValue: word)) }
    }
}
