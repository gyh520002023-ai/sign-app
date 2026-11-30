import Foundation
import Zsign

/// App 内自检：验证 zip 读写、描述文件解析、zsign 签名链路
enum SelfTest {
    struct Result {
        var name: String
        var ok: Bool
        var detail: String
    }

    static func run(completion: @escaping ([Result]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var results: [Result] = []
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("selftest-" + UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: tmp) }

            // 1. Zip 往返
            do {
                let payload = tmp.appendingPathComponent("Payload/Demo.app", isDirectory: true)
                try fm.createDirectory(at: payload, withIntermediateDirectories: true)
                try Data("hello".utf8).write(to: payload.appendingPathComponent("test.txt"))
                let zipData = try ZipHelper.zip(directory: tmp)
                let outDir = tmp.appendingPathComponent("unzipped", isDirectory: true)
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                try ZipHelper.extract(zipData, to: outDir)
                let back = try Data(contentsOf: outDir.appendingPathComponent("Payload/Demo.app/test.txt"))
                results.append(Result(name: "Zip 压缩/解压", ok: back == Data("hello".utf8), detail: "往返数据一致"))
            } catch {
                results.append(Result(name: "Zip 压缩/解压", ok: false, detail: error.localizedDescription))
            }

            // 2. 描述文件解析
            do {
                let plist: [String: Any] = [
                    "Name": "Test Profile",
                    "TeamName": "Test Team",
                    "TeamIdentifier": ["ABCDE12345"],
                    "AppIDName": "Test App",
                    "ExpirationDate": Date(timeIntervalSinceNow: 86400),
                    "Entitlements": ["application-identifier": "ABCDE12345.com.test.app"],
                ]
                let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                var fake = Data("BINARYJUNK".utf8)
                fake.append(plistData)
                fake.append(Data("MOREJUNK".utf8))
                let info = ProvisionParser.parse(fake)
                let ok = info?.teamName == "Test Team" && info?.applicationIdentifier == "ABCDE12345.com.test.app"
                results.append(Result(name: "描述文件解析", ok: ok, detail: ok ? "字段解析正确" : "字段不匹配"))
            } catch {
                results.append(Result(name: "描述文件解析", ok: false, detail: error.localizedDescription))
            }

            // 3. zsign Ad-hoc 签名（用本 App 的可执行文件做样本）
            do {
                guard let exe = Bundle.main.executableURL else {
                    throw NSError(domain: "SelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到可执行文件"])
                }
                let appDir = tmp.appendingPathComponent("SignTest.app", isDirectory: true)
                try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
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
                let signed = Zsign.checkSigned(appExecutable: exeDest.path)
                results.append(Result(name: "zsign Ad-hoc 签名", ok: ok && signed,
                                      detail: ok ? (signed ? "签名成功且校验通过" : "签名完成但校验未通过") : "签名失败"))
            } catch {
                results.append(Result(name: "zsign Ad-hoc 签名", ok: false, detail: error.localizedDescription))
            }

            DispatchQueue.main.async { completion(results) }
        }
    }
}
