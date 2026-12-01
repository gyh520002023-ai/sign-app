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

        // 注意：zsign 底层会无条件调用 completion 回调，传 nil 会闪退，必须传非空回调
        let ok = Zsign.sign(appPath: appDir.path, adhoc: true) { _ in }
        XCTAssertTrue(ok, "zsign adhoc sign should succeed")
        XCTAssertTrue(Zsign.checkSigned(appExecutable: exeDest.path), "signed executable should verify")
    }

    func testBlake3Vectors() {
        XCTAssertEqual(Blake3.hashHex(Data()),
                       "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
        XCTAssertEqual(Blake3.hashHex(Data("abc".utf8)),
                       "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
        XCTAssertEqual(Blake3.hashHex(Data(repeating: 0x61, count: 1025)),
                       "c59d2e12583df14d951e757a42f1734d355c8c5b1db6b6a33ab2bfabeed40c7d")
        XCTAssertEqual(Blake3.hashHex(Data(repeating: 0x61, count: 2048)),
                       "11654ac17d073b0905429320fee0a34776cb5f10a9767287c70b627fc4f45539")
    }

    func testPagesHash() {
        // 与 wrangler 一致：BLAKE3(base64(内容) + 扩展名) hex 前 32 位
        XCTAssertEqual(CloudflarePages.pagesHash(data: Data("hello ota".utf8), ext: "txt"),
                       "a906eca596f409b45ec311ae4932a42f")
    }
}
