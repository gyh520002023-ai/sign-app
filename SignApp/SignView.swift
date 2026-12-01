import SwiftUI
import UIKit
import Zsign

/// 证书状态检查（0 正常 / 1 已吊销 / 2 出错）
enum ZsignCheck {
    static func check(provisionPath: String, p12Path: String, p12Password: String,
                      completion: @escaping (Int32, Date?, String?) -> Void) {
        Zsign.checkRevokage(provisionPath: provisionPath, p12Path: p12Path, p12Password: p12Password) { status, date, err in
            completion(status, date, err)
        }
    }
}

// MARK: - 签名页

struct SignView: View {
    let app: ImportedApp
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCertId: String? = nil
    @State private var adhoc = false
    @State private var bundleId = ""
    @State private var displayName = ""
    @State private var version = ""
    @State private var removeProvision = false
    @State private var stage: String? = nil
    @State private var errorMsg: String? = nil
    @State private var doneSigned: SignedApp? = nil
    @State private var shareItem: URL? = nil
    @State private var showOtaSheet = false
    @State private var otaBaseURL = ""
    @State private var showOtaShare = false
    @State private var otaShareURLs: [URL] = []
    @State private var uploading = false
    @State private var uploadStage: String? = nil
    @State private var installLink: String? = nil
    @State private var copiedLink = false

    private var selectedCert: CertPair? {
        store.certs.first { $0.id == selectedCertId } ?? store.certs.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("应用") {
                    LabeledContent("名称", value: app.displayName)
                    LabeledContent("包名", value: app.bundleId)
                    LabeledContent("版本", value: app.version)
                }
                Section("签名方式") {
                    Toggle("Ad-hoc 签名（无证书）", isOn: $adhoc)
                    if !adhoc {
                        if store.certs.isEmpty {
                            Text("还没有证书，请先到「证书」页导入")
                                .foregroundStyle(.red)
                        } else {
                            Picker("证书", selection: Binding(
                                get: { selectedCert?.id ?? "" },
                                set: { selectedCertId = $0 }
                            )) {
                                ForEach(store.certs) { cert in
                                    Text(cert.name).tag(cert.id)
                                }
                            }
                        }
                    }
                }
                Section("自定义（留空则不修改）") {
                    TextField("新包名 Bundle ID", text: $bundleId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("新显示名称", text: $displayName)
                    TextField("新版本号", text: $version)
                        .keyboardType(.decimalPad)
                    Toggle("移除描述文件", isOn: $removeProvision)
                }
                if let stage {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(stage)
                        }
                    }
                }
                if let done = doneSigned {
                    Section("完成") {
                        Label("签名成功：\(done.fileName)", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Button {
                            shareItem = store.signedURL(done)
                        } label: {
                            Label("分享 / 保存 IPA", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            if otaBaseURL.isEmpty { otaBaseURL = store.otaBaseURL }
                            showOtaSheet = true
                        } label: {
                            Label("生成 OTA 安装文件", systemImage: "link")
                        }
                        Button {
                            uploadOta()
                        } label: {
                            Label(uploading ? (uploadStage ?? "正在上传…") : "上传并生成安装链接", systemImage: "icloud.and.arrow.up")
                        }
                        .disabled(uploading)
                        if let link = installLink {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("安装链接（手机浏览器打开）")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Text(link)
                                    .font(.system(size: 13))
                                    .textSelection(.enabled)
                                Button {
                                    UIPasteboard.general.string = link
                                    copiedLink = true
                                } label: {
                                    Label(copiedLink ? "已复制" : "复制链接", systemImage: "doc.on.doc")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("签名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("开始签名") { startSign() }
                        .disabled(stage != nil || (!adhoc && store.certs.isEmpty))
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $shareItem) { url in
                ShareSheet(items: [url])
            }
            .sheet(isPresented: $showOtaSheet) {
                NavigationStack {
                    Form {
                        Section("托管地址") {
                            TextField("https://你的域名/目录", text: $otaBaseURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                            Text("生成后把 3 个文件（IPA、manifest、install 页面）上传到这个 HTTPS 地址下，手机打开 install 页面点「点击安装」即可。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .navigationTitle("OTA 安装")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("取消") { showOtaSheet = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("生成") { generateOta() }
                                .fontWeight(.semibold)
                        }
                    }
                }
            }
            .sheet(isPresented: $showOtaShare) {
                ShareSheet(items: otaShareURLs)
            }
            .alert("签名失败", isPresented: Binding(
                get: { errorMsg != nil },
                set: { if !$0 { errorMsg = nil } }
            )) {
                Button("好", role: .cancel) { errorMsg = nil }
            } message: {
                Text(errorMsg ?? "")
            }
        }
    }

    private func setStage(_ s: String?) {
        DispatchQueue.main.async { stage = s }
    }

    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func makeOtaFiles(done: SignedApp, base: String) -> (manifestName: String, manifestData: Data, htmlName: String, htmlData: Data) {
        let encName = done.fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? done.fileName
        let ipaURLStr = "\(base)/\(encName)"
        let stem = (done.fileName as NSString).deletingPathExtension
        let manifestName = stem + "-manifest.plist"
        let htmlName = stem + "-install.html"
        let manifest = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>\(xmlEscape(ipaURLStr))</string>
                        </dict>
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>\(xmlEscape(done.bundleId))</string>
                        <key>bundle-version</key>
                        <string>\(xmlEscape(done.version))</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>\(xmlEscape(done.name))</string>
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>
        """
        let encManifest = manifestName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? manifestName
        let manifestURLStr = "\(base)/\(encManifest)"
        let html = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>安装 \(xmlEscape(done.name))</title></head>
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding:40px 20px">
        <h2>\(xmlEscape(done.name))</h2>
        <p><a href="itms-services://?action=download-manifest&url=\(manifestURLStr)" style="display:inline-block;padding:14px 28px;background:#007aff;color:#fff;border-radius:10px;text-decoration:none;font-size:17px">点击安装</a></p>
        </body>
        </html>
        """
        return (manifestName, Data(manifest.utf8), htmlName, Data(html.utf8))
    }

    private func generateOta() {
        guard let done = doneSigned else { return }
        var base = otaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard base.hasPrefix("https://") else {
            errorMsg = "OTA 地址必须是 https:// 开头"
            return
        }
        let ota = makeOtaFiles(done: done, base: base)
        let manifestURL = store.signedDir.appendingPathComponent(ota.manifestName)
        let htmlURL = store.signedDir.appendingPathComponent(ota.htmlName)
        do {
            try ota.manifestData.write(to: manifestURL)
            try ota.htmlData.write(to: htmlURL)
            otaShareURLs = [store.signedURL(done), manifestURL, htmlURL]
            showOtaSheet = false
            showOtaShare = true
        } catch {
            errorMsg = "生成 OTA 文件失败：\(error.localizedDescription)"
        }
    }

    private func uploadOta() {
        guard let done = doneSigned else { return }
        let config = store.cfConfig
        guard !config.token.isEmpty else {
            errorMsg = "请先到「设置」页填写 Cloudflare API Token"
            return
        }
        var base = config.baseURL
        while base.hasSuffix("/") { base.removeLast() }
        guard base.hasPrefix("https://") else {
            errorMsg = "托管地址必须是 https:// 开头，请到「设置」页检查"
            return
        }
        let ota = makeOtaFiles(done: done, base: base)
        uploading = true
        uploadStage = "正在准备…"
        installLink = nil
        copiedLink = false
        Task {
            do {
                let ipaData = try Data(contentsOf: store.signedURL(done))
                guard ipaData.count <= 25_000_000 else {
                    throw NSError(domain: "OTA", code: 1, userInfo: [NSLocalizedDescriptionKey: "IPA 超过 Pages 单文件 25MB 上限，无法上传"])
                }
                var files: [(path: String, data: Data, contentType: String)] = [
                    ("/" + done.fileName, ipaData, "application/octet-stream"),
                    ("/" + ota.manifestName, ota.manifestData, "text/xml"),
                    ("/" + ota.htmlName, ota.htmlData, "text/html")
                ]
                if store.otaManifest["/index.html"] == nil {
                    let index = "<!DOCTYPE html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>OTA</title></head><body style=\"font-family:-apple-system,sans-serif;text-align:center;padding:40px 20px\"><h2>OTA 托管</h2><p>安装链接由签名助手生成。</p></body></html>"
                    files.append(("/index.html", Data(index.utf8), "text/html"))
                }
                let newManifest = try await CloudflarePages.deploy(files: files, existing: store.otaManifest, config: config) { stage in
                    DispatchQueue.main.async { uploadStage = stage }
                }
                await MainActor.run {
                    store.otaManifest = newManifest
                    store.save()
                    uploading = false
                    uploadStage = nil
                    let encHtml = ota.htmlName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ota.htmlName
                    installLink = "\(base)/\(encHtml)"
                }
            } catch {
                await MainActor.run {
                    uploading = false
                    uploadStage = nil
                    errorMsg = "上传失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func startSign() {
        let cert = adhoc ? nil : selectedCert
        let ipaURL = store.appURL(app)
        let outName = (displayName.isEmpty ? app.displayName : displayName) + "-signed.ipa"
        let outURL = store.signedDir.appendingPathComponent(outName)
        let bid = bundleId, dname = displayName, ver = version, rp = removeProvision, useAdhoc = adhoc

        setStage("正在解压 IPA…")
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: tmp) }
            do {
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                let data = try Data(contentsOf: ipaURL)
                try ZipHelper.extract(data, to: tmp)
                let payload = tmp.appendingPathComponent("Payload")
                let contents = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
                guard let appDir = contents.first(where: { $0.pathExtension == "app" }) else {
                    throw NSError(domain: "Sign", code: 1, userInfo: [NSLocalizedDescriptionKey: "IPA 中找不到 .app"])
                }

                setStage("正在签名…")
                // 注意：zsign 底层会无条件调用 completion 回调，传 nil 会闪退，必须传非空回调
                let ok = Zsign.sign(
                    appPath: appDir.path,
                    provisionPath: cert.map { store.provURL($0).path } ?? "",
                    p12Path: cert.map { store.p12URL($0).path } ?? "",
                    p12Password: cert?.password ?? "",
                    entitlementsPath: "",
                    customIdentifier: bid,
                    customName: dname,
                    customVersion: ver,
                    adhoc: useAdhoc,
                    removeProvision: rp
                ) { _ in }
                guard ok else {
                    throw NSError(domain: "Sign", code: 2, userInfo: [NSLocalizedDescriptionKey: "zsign 签名失败，请检查证书和密码"])
                }

                setStage("正在打包 IPA…")
                let ipaData = try ZipHelper.zip(directory: tmp)
                try ipaData.write(to: outURL)

                let signed = SignedApp(
                    name: dname.isEmpty ? app.displayName : dname,
                    bundleId: bid.isEmpty ? app.bundleId : bid,
                    version: ver.isEmpty ? app.version : ver,
                    fileName: outName,
                    certName: cert?.name ?? "Ad-hoc"
                )
                DispatchQueue.main.async {
                    store.signedApps.insert(signed, at: 0)
                    store.save()
                    doneSigned = signed
                    stage = nil
                }
            } catch {
                DispatchQueue.main.async {
                    stage = nil
                    errorMsg = error.localizedDescription
                }
            }
        }
    }
}
