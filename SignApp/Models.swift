import Foundation
import UIKit

// MARK: - 数据模型

struct CertPair: Identifiable, Codable {
    var id: String = UUID().uuidString
    var name: String
    var teamName: String
    var appId: String
    var password: String
    var expiry: Date?
    var statusNote: String? = nil
    var createdAt: Date = Date()
}

struct ImportedApp: Identifiable, Codable {
    var id: String = UUID().uuidString
    var fileName: String
    var displayName: String
    var bundleId: String
    var version: String
    var sizeMB: Double
    var importedAt: Date = Date()
}

struct SignedApp: Identifiable, Codable {
    var id: String = UUID().uuidString
    var name: String
    var bundleId: String
    var version: String
    var fileName: String
    var certName: String
    var signedAt: Date = Date()
}

// MARK: - 存储

final class Store: ObservableObject {
    @Published var certs: [CertPair] = []
    @Published var apps: [ImportedApp] = []
    @Published var signedApps: [SignedApp] = []

    // OTA 托管（Cloudflare Pages）设置，只保存在本机
    @Published var cfToken: String = ""
    @Published var cfAccountId: String = "ca5ece7717a29170c011d1269ff377f4"
    @Published var cfProject: String = "ota"
    @Published var otaBaseURL: String = "https://ota-4sv.pages.dev"
    // 已部署到 Pages 的文件清单 path -> hash（每次部署合并保留，旧安装链接不失效）
    @Published var otaManifest: [String: String] = [:]

    var cfConfig: CFPagesConfig {
        CFPagesConfig(token: cfToken.trimmingCharacters(in: .whitespacesAndNewlines),
                      accountId: cfAccountId.trimmingCharacters(in: .whitespacesAndNewlines),
                      project: cfProject.trimmingCharacters(in: .whitespacesAndNewlines),
                      baseURL: otaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    let fm = FileManager.default

    var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    var certsDir: URL { docs.appendingPathComponent("Certs", isDirectory: true) }
    var appsDir: URL { docs.appendingPathComponent("Apps", isDirectory: true) }
    var signedDir: URL { docs.appendingPathComponent("Signed", isDirectory: true) }

    init() {
        for d in [certsDir, appsDir, signedDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        load()
    }

    func certDir(_ cert: CertPair) -> URL { certsDir.appendingPathComponent(cert.id, isDirectory: true) }
    func p12URL(_ cert: CertPair) -> URL { certDir(cert).appendingPathComponent("cert.p12") }
    func provURL(_ cert: CertPair) -> URL { certDir(cert).appendingPathComponent("cert.mobileprovision") }
    func appURL(_ app: ImportedApp) -> URL { appsDir.appendingPathComponent(app.id).appendingPathExtension("ipa") }
    func iconURL(_ app: ImportedApp) -> URL { appsDir.appendingPathComponent(app.id + ".png") }
    func signedURL(_ app: SignedApp) -> URL { signedDir.appendingPathComponent(app.fileName) }

    func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(certs) { try? d.write(to: docs.appendingPathComponent("certs.json")) }
        if let d = try? enc.encode(apps) { try? d.write(to: docs.appendingPathComponent("apps.json")) }
        if let d = try? enc.encode(signedApps) { try? d.write(to: docs.appendingPathComponent("signed.json")) }
        let cf = CFSettings(token: cfToken, accountId: cfAccountId, project: cfProject, baseURL: otaBaseURL)
        if let d = try? enc.encode(cf) { try? d.write(to: docs.appendingPathComponent("cfsettings.json")) }
        if let d = try? enc.encode(otaManifest) { try? d.write(to: docs.appendingPathComponent("otamanifest.json")) }
    }

    func load() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: docs.appendingPathComponent("certs.json")),
           let v = try? dec.decode([CertPair].self, from: d) { certs = v }
        if let d = try? Data(contentsOf: docs.appendingPathComponent("apps.json")),
           let v = try? dec.decode([ImportedApp].self, from: d) { apps = v }
        if let d = try? Data(contentsOf: docs.appendingPathComponent("signed.json")),
           let v = try? dec.decode([SignedApp].self, from: d) { signedApps = v }
        if let d = try? Data(contentsOf: docs.appendingPathComponent("cfsettings.json")),
           let v = try? dec.decode(CFSettings.self, from: d) {
            cfToken = v.token
            cfAccountId = v.accountId
            cfProject = v.project
            otaBaseURL = v.baseURL
        }
        if let d = try? Data(contentsOf: docs.appendingPathComponent("otamanifest.json")),
           let v = try? dec.decode([String: String].self, from: d) { otaManifest = v }
    }
}

struct CFSettings: Codable {
    var token: String
    var accountId: String
    var project: String
    var baseURL: String
}

// MARK: - 描述文件解析

enum ProvisionParser {
    struct Info {
        var name: String = ""
        var teamName: String = ""
        var teamId: String = ""
        var appIdName: String = ""
        var applicationIdentifier: String = ""
        var expiry: Date? = nil
        var certName: String = ""
        var deviceCount: Int = 0
        var devices: [String] = []
    }

    static func parse(_ data: Data) -> Info? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        var info = Info()
        info.name = dict["Name"] as? String ?? ""
        info.teamName = dict["TeamName"] as? String ?? ""
        info.teamId = (dict["TeamIdentifier"] as? [String])?.first ?? ""
        info.appIdName = dict["AppIDName"] as? String ?? ""
        info.expiry = dict["ExpirationDate"] as? Date
        if let ent = dict["Entitlements"] as? [String: Any] {
            info.applicationIdentifier = ent["application-identifier"] as? String ?? ""
        }
        info.devices = dict["ProvisionedDevices"] as? [String] ?? []
        info.deviceCount = info.devices.count
        if let certs = dict["DeveloperCertificates"] as? [Data], let first = certs.first,
           let cert = SecCertificateCreateWithData(nil, first as CFData),
           let summary = SecCertificateCopySubjectSummary(cert) {
            info.certName = summary as String
        }
        return info
    }
}

// MARK: - IPA 信息解析

enum IPAParser {
    struct Info {
        var displayName: String = ""
        var bundleId: String = ""
        var version: String = ""
        var iconData: Data? = nil
    }

    /// 解压到临时目录并解析 .app 信息；返回信息和解压目录
    static func parse(ipaURL: URL) throws -> (info: Info, extractedDir: URL) {
        let data = try Data(contentsOf: ipaURL)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try ZipHelper.extract(data, to: tmp)

        let payload = tmp.appendingPathComponent("Payload")
        let contents = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
        guard let appDir = contents.first(where: { $0.pathExtension == "app" }) else {
            throw NSError(domain: "IPAParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "IPA 中找不到 .app"])
        }
        let plistURL = appDir.appendingPathComponent("Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let obj = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        guard let dict = obj as? [String: Any] else {
            throw NSError(domain: "IPAParser", code: 2, userInfo: [NSLocalizedDescriptionKey: "Info.plist 解析失败"])
        }
        var info = Info()
        info.displayName = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? appDir.deletingPathExtension().lastPathComponent
        info.bundleId = dict["CFBundleIdentifier"] as? String ?? ""
        info.version = dict["CFBundleShortVersionString"] as? String ?? ""

        // 图标
        var iconNames: [String] = []
        if let icons = dict["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            iconNames = files
        }
        for name in iconNames.reversed() {
            for suffix in ["@3x.png", "@2x.png", ".png", ""] {
                let url = appDir.appendingPathComponent(name + suffix)
                if let d = try? Data(contentsOf: url), UIImage(data: d) != nil {
                    info.iconData = d
                    break
                }
            }
            if info.iconData != nil { break }
        }
        return (info, tmp)
    }
}
