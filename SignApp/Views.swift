import SwiftUI
import UniformTypeIdentifiers

// MARK: - 应用页

struct AppsView: View {
    @EnvironmentObject private var store: Store
    @State private var showImporter = false
    @State private var signingApp: ImportedApp? = nil
    @State private var errorMsg: String? = nil
    @State private var shareItem: URL? = nil

    var body: some View {
        NavigationStack {
            List {
                if !store.signedApps.isEmpty {
                    Section("已签名") {
                        ForEach(store.signedApps) { app in
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 26))
                                    .foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.system(size: 16, weight: .medium))
                                    Text("\(app.bundleId) · v\(app.version)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Text("证书：\(app.certName)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    shareItem = store.signedURL(app)
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { idx in
                            for i in idx {
                                try? FileManager.default.removeItem(at: store.signedURL(store.signedApps[i]))
                            }
                            store.signedApps.remove(atOffsets: idx)
                            store.save()
                        }
                    }
                }
                Section("待签名") {
                    if store.apps.isEmpty {
                        Text("还没有应用，点右上角 + 导入 IPA")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.apps) { app in
                        Button { signingApp = app } label: {
                            HStack(spacing: 12) {
                                appIcon(app)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.displayName)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(.black)
                                    Text("\(app.bundleId) · v\(app.version)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Text(String(format: "%.1f MB", app.sizeMB))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { idx in
                        for i in idx {
                            try? FileManager.default.removeItem(at: store.appURL(store.apps[i]))
                            try? FileManager.default.removeItem(at: store.iconURL(store.apps[i]))
                        }
                        store.apps.remove(atOffsets: idx)
                        store.save()
                    }
                }
            }
            .navigationTitle("应用")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(allowsMultipleSelection: false) { urls in
                    if let url = urls.first { handleImport(url) }
                }
            }
            .sheet(item: $signingApp) { app in
                SignView(app: app)
            }
            .sheet(item: $shareItem) { url in
                ShareSheet(items: [url])
            }
            .alert("出错了", isPresented: Binding(
                get: { errorMsg != nil },
                set: { if !$0 { errorMsg = nil } }
            )) {
                Button("好", role: .cancel) { errorMsg = nil }
            } message: {
                Text(errorMsg ?? "")
            }
        }
    }

    @ViewBuilder
    private func appIcon(_ app: ImportedApp) -> some View {
        if let data = try? Data(contentsOf: store.iconURL(app)), let img = UIImage(data: data) {
            Image(uiImage: img)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 40))
                .foregroundStyle(.gray)
                .frame(width: 44, height: 44)
        }
    }

    private func handleImport(_ url: URL) {
        guard url.pathExtension.lowercased() == "ipa" else {
            errorMsg = "请选择 .ipa 文件"
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let (info, tmpDir) = try IPAParser.parse(ipaURL: url)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            var app = ImportedApp(
                fileName: url.lastPathComponent,
                displayName: info.displayName,
                bundleId: info.bundleId,
                version: info.version,
                sizeMB: Double((try? Data(contentsOf: url).count) ?? 0) / 1_000_000
            )
            try FileManager.default.copyItem(at: url, to: store.appURL(app))
            if let icon = info.iconData {
                try? icon.write(to: store.iconURL(app))
            }
            app.sizeMB = Double((try? FileManager.default.attributesOfItem(atPath: store.appURL(app).path)[.size] as? Int) ?? 0) / 1_000_000
            store.apps.insert(app, at: 0)
            store.save()
        } catch {
            errorMsg = "导入失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 证书页

struct CertsView: View {
    @EnvironmentObject private var store: Store
    @State private var showImporter = false
    @State private var pendingP12: URL? = nil
    @State private var pendingProv: URL? = nil
    @State private var showPasswordAlert = false
    @State private var password = ""
    @State private var errorMsg: String? = nil
    @State private var checking = false
    @State private var detailCert: CertPair? = nil

    var body: some View {
        NavigationStack {
            List {
                if store.certs.isEmpty {
                    Text("还没有证书，点右上角 + 导入 .p12 和 .mobileprovision")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.certs) { cert in
                    Button { detailCert = cert } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(cert.name)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("团队：\(cert.teamName)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Text("App ID：\(cert.appId)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            if let exp = cert.expiry {
                                Text("到期：\(exp.formatted(date: .abbreviated, time: .omitted))\(exp < Date() ? "（已过期）" : "")")
                                    .font(.system(size: 13))
                                    .foregroundStyle(exp < Date() ? .red : .secondary)
                            }
                            if let note = cert.statusNote {
                                Text(note)
                                    .font(.system(size: 13))
                                    .foregroundStyle(note.hasPrefix("证书已吊销") ? .red : .secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in
                    for i in idx {
                        try? FileManager.default.removeItem(at: store.certDir(store.certs[i]))
                    }
                    store.certs.remove(atOffsets: idx)
                    store.save()
                }
            }
            .navigationTitle("证书")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(allowsMultipleSelection: true) { urls in
                    var p12: URL? = nil
                    var prov: URL? = nil
                    for url in urls {
                        switch url.pathExtension.lowercased() {
                        case "p12": p12 = copyToTemp(url)
                        case "mobileprovision": prov = copyToTemp(url)
                        default: break
                        }
                    }
                    guard let p12, let prov else {
                        errorMsg = "请同时选中 .p12 证书和 .mobileprovision 描述文件（可多选）"
                        return
                    }
                    pendingP12 = p12
                    pendingProv = prov
                    password = ""
                    showPasswordAlert = true
                }
            }
            .sheet(item: $detailCert) { cert in
                CertDetailView(cert: cert)
            }
            .alert("输入 p12 密码", isPresented: $showPasswordAlert) {
                SecureField("密码", text: $password)
                Button("取消", role: .cancel) {}
                Button("验证并保存") { validateAndSave() }
            } message: {
                Text("密码只保存在本机应用沙盒内。")
            }
            .alert("出错了", isPresented: Binding(
                get: { errorMsg != nil },
                set: { if !$0 { errorMsg = nil } }
            )) {
                Button("好", role: .cancel) { errorMsg = nil }
            } message: {
                Text(errorMsg ?? "")
            }
            .overlay {
                if checking {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在验证证书…")
                    }
                    .padding(20)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func copyToTemp(_ url: URL) -> URL? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            errorMsg = "读取文件失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func validateAndSave() {
        guard let p12 = pendingP12, let prov = pendingProv else { return }
        checking = true
        let pwd = password
        ZsignCheck.check(provisionPath: prov.path, p12Path: p12.path, p12Password: pwd) { status, expiry, err in
            DispatchQueue.main.async {
                checking = false
                // 只有密码类错误才阻止导入；OCSP 在线吊销检查失败（网络/响应异常）不阻止保存，
                // 因为密码对错在加载证书阶段就已判定，吊销状态只是附加信息
                let errText = err ?? ""
                let isPasswordError = errText.localizedCaseInsensitiveContains("password")
                    || errText.contains("Error loading certificate")
                if status == 2 && isPasswordError {
                    errorMsg = "p12 密码不对，请重新输入"
                    return
                }
                let note: String
                switch status {
                case 0: note = "证书有效"
                case 1: note = "证书已吊销，签名的 App 可能无法安装"
                default: note = "吊销状态未知（在线检查失败，不影响签名）"
                }
                let provData = (try? Data(contentsOf: prov)) ?? Data()
                let info = ProvisionParser.parse(provData)
                var cert = CertPair(
                    name: info?.certName.isEmpty == false ? info!.certName : (info?.name ?? "证书"),
                    teamName: info?.teamName ?? "",
                    appId: info?.applicationIdentifier ?? "",
                    password: pwd,
                    expiry: expiry ?? info?.expiry,
                    statusNote: note
                )
                let dir = store.certDir(cert)
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: p12, to: store.p12URL(cert))
                    try FileManager.default.copyItem(at: prov, to: store.provURL(cert))
                    cert.name = cert.name.isEmpty ? "证书" : cert.name
                    store.certs.insert(cert, at: 0)
                    store.save()
                } catch {
                    errorMsg = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 证书详情（UDID 列表与检查）

struct CertDetailView: View {
    let cert: CertPair
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var checkUdid = ""
    @State private var checkResult: String? = nil
    @State private var checkOK = false

    private var info: ProvisionParser.Info? {
        guard let data = try? Data(contentsOf: store.provURL(cert)) else { return nil }
        return ProvisionParser.parse(data)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("证书") {
                    LabeledContent("名称", value: cert.name)
                    LabeledContent("团队", value: cert.teamName)
                    LabeledContent("App ID", value: cert.appId)
                    if let exp = cert.expiry {
                        LabeledContent("到期", value: exp.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let note = cert.statusNote {
                        LabeledContent("状态", value: note)
                    }
                }
                Section("描述文件包含的 UDID（\(info?.devices.count ?? 0) 台）") {
                    if let devices = info?.devices, !devices.isEmpty {
                        ForEach(devices, id: \.self) { udid in
                            Text(udid)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    } else {
                        Text("没有设备列表：这类描述文件不限制设备（企业/分发），或解析失败。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("检查 UDID 是否在描述文件里") {
                    TextField("粘贴 UDID", text: $checkUdid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 13, design: .monospaced))
                    Button("检查") {
                        let target = checkUdid.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !target.isEmpty else { return }
                        let devices = info?.devices ?? []
                        if devices.isEmpty {
                            checkOK = true
                            checkResult = "该描述文件不限制设备，任何 UDID 都可安装"
                        } else if devices.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) {
                            checkOK = true
                            checkResult = "在描述文件里，可以安装"
                        } else {
                            checkOK = false
                            checkResult = "不在描述文件里，签了也装不上。需要去苹果开发者后台把这个 UDID 加进去，重新生成描述文件再导入。"
                        }
                    }
                    if let r = checkResult {
                        Label(r, systemImage: checkOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(checkOK ? .green : .red)
                            .font(.system(size: 13))
                    }
                    Text("本机 UDID 获取：数据线连电脑，爱思助手或 Finder 里就能看到，复制过来粘贴检查。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("证书详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @State private var selfTestResults: [SelfTest.Result]? = nil
    @State private var runningSelfTest = false

    var body: some View {
        NavigationStack {
            List {
                Section("OTA 托管（Cloudflare Pages）") {
                    SecureField("API Token", text: $store.cfToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Account ID", text: $store.cfAccountId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("项目名", text: $store.cfProject)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("托管地址", text: $store.otaBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("签名后点「上传并生成安装链接」，会把 IPA 传到这个 Pages 项目并生成安装页。令牌只保存在本机。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .onChange(of: store.cfToken) { _ in store.save() }
                .onChange(of: store.cfAccountId) { _ in store.save() }
                .onChange(of: store.cfProject) { _ in store.save() }
                .onChange(of: store.otaBaseURL) { _ in store.save() }
                Section("自检") {
                    Button {
                        runningSelfTest = true
                        selfTestResults = nil
                        SelfTest.run { results in
                            selfTestResults = results
                            runningSelfTest = false
                        }
                    } label: {
                        HStack {
                            Text("运行自检（zip / 解析 / 签名）")
                            Spacer()
                            if runningSelfTest { ProgressView() }
                        }
                    }
                    .disabled(runningSelfTest)
                    if let results = selfTestResults {
                        ForEach(results, id: \.name) { r in
                            HStack(spacing: 8) {
                                Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(r.ok ? .green : .red)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.name)
                                    Text(r.detail)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("关于") {
                    HStack {
                        Text("签名助手")
                        Spacer()
                        Text("1.0").foregroundStyle(.secondary)
                    }
                    Text("基于开源 zsign 在本机签名 IPA。证书和密码只保存在本机沙盒，不上传任何服务器。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Section("使用说明") {
                    Text("1. 在「证书」页导入 .p12 证书和 .mobileprovision 描述文件，输入 p12 密码。")
                    Text("2. 在「应用」页导入 IPA，点开选择证书后签名。")
                    Text("3. 签名完成后在「已签名」里点分享，存到文件或发给安装工具。")
                    Text("注意：描述文件里的设备 UDID 必须包含你的 iPhone 才能安装；个人证书一般 7 天或 1 年到期。")
                }
                .font(.system(size: 14))
            }
            .navigationTitle("设置")
        }
    }
}

// MARK: - 文件选择（UIKit，避免 SwiftUI fileImporter 在部分 iOS 版本上点选无反应）

struct DocumentPicker: UIViewControllerRepresentable {
    var allowsMultipleSelection: Bool
    var onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .item], asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - 分享

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}
