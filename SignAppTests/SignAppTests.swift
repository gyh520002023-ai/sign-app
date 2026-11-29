import XCTest
@testable import SignApp
import Zsign

final class SignAppTests: XCTestCase {

    func testZipRoundtrip() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let appDir = tmp.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        let payload = Data(repeating: 0xAB, count: 100_000)
        try payload.write(to: appDir.appendingPathComponent("blob.bin"))
        try Data("hello zip".utf8).write(to: appDir.appendingPathComponent("note.txt"))

        let zipData = try ZipHelper.zip(directory: tmp)
        XCTAssertFalse(zipData.isEmpty)

        let outDir = tmp.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        try ZipHelper.extract(zipData, to: outDir)
        let back = try Data(contentsOf: outDir.appendingPathComponent("Payload/Demo.app/blob.bin"))
        XCTAssertEqual(back, payload)
        let note = try Data(contentsOf: outDir.appendingPathComponent("Payload/Demo.app/note.txt"))
        XCTAssertEqual(note, Data("hello zip".utf8))
    }

    func testProvisionParse() throws {
        let plist: [String: Any] = [
            "Name": "CI Profile",
            "TeamName": "CI Team",
            "TeamIdentifier": ["TEAM123456"],
            "AppIDName": "CI App",
            "ExpirationDate": Date(timeIntervalSinceNow: 3600),
            "Entitlements": ["application-identifier": "TEAM123456.com.ci.app"],
            "ProvisionedDevices": ["udid1", "udid2"],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        var fake = Data("JUNK".utf8)
        fake.append(plistData)
        fake.append(Data("JUNK".utf8))
        let info = ProvisionParser.parse(fake)
        XCTAssertEqual(info?.teamName, "CI Team")
        XCTAssertEqual(info?.teamId, "TEAM123456")
        XCTAssertEqual(info?.applicationIdentifier, "TEAM123456.com.ci.app")
        XCTAssertEqual(info?.deviceCount, 2)
        XCTAssertNotNil(info?.expiry)
    }

    func testAdhocSign() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("zsign adhoc signing crashes on simulator binaries; covered by on-device self-test")
        #else
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let appDir = tmp.appendingPathComponent("SignTest.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)

        // 用测试宿主 App 的可执行文件作为 Mach-O 样本
        let exe = try XCTUnwrap(Bundle.main.executableURL)
        let exeDest = appDir.appendingPathComponent("SignTest")
        try fm.copyItem(at: exe, to: exeDest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exeDest.path)

        let plist: [String: Any] = [
            "CFBundleExecutable": "SignTest",
            "CFBundleIdentifier": "com.test.signtest",
            "CFBundleName": "SignTest",
            "CFBundlePackageType": "APPL",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appDir.appendingPathComponent("Info.plist"))

        let ok = Zsign.sign(appPath: appDir.path, adhoc: true)
        XCTAssertTrue(ok, "zsign adhoc sign should succeed")
        XCTAssertTrue(Zsign.checkSigned(appExecutable: exeDest.path), "signed executable should verify")
        #endif
    }
}
