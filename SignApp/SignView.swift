import SwiftUI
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
