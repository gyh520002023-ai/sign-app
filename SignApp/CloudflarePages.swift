import Foundation

// MARK: - Cloudflare Pages 上传（OTA 托管）
// 流程与 wrangler pages deploy 一致：
// 1. GET  /accounts/{id}/pages/projects/{name}/upload-token  -> JWT
// 2. POST /pages/assets/check-missing   {hashes:[...]}        (JWT)
// 3. POST /pages/assets/upload          [{key,value,metadata,base64}] (JWT)
// 4. POST /pages/assets/upsert-hashes   {hashes:[...]}        (JWT)
// 5. POST /accounts/{id}/pages/projects/{name}/deployments    (API Token, multipart manifest+branch)
// 资产哈希 = BLAKE3(base64(内容) + 扩展名) hex 前 32 位

struct CFPagesConfig {
    var token: String
    var accountId: String
    var project: String
    var baseURL: String
}

enum CFPagesError: LocalizedError {
    case api(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .api(let m): return "Cloudflare 接口错误：\(m)"
        case .badResponse(let m): return "Cloudflare 响应异常：\(m)"
        }
    }
}

enum CloudflarePages {
    private static let apiBase = "https://api.cloudflare.com/client/v4"

    static func pagesHash(data: Data, ext: String) -> String {
        let input = Data((data.base64EncodedString() + ext).utf8)
        return String(Blake3.hashHex(input).prefix(32))
    }

    /// 上传新文件并发布部署；existing 为之前已部署的 manifest（会合并保留，旧链接不失效）
    /// 返回合并后的完整 manifest
    static func deploy(files: [(path: String, data: Data, contentType: String)],
                       existing: [String: String],
                       config: CFPagesConfig,
                       progress: @escaping (String) -> Void) async throws -> [String: String] {
        var manifest = existing
        var byHash: [String: (data: Data, contentType: String)] = [:]
        for f in files {
            let ext = (f.path as NSString).pathExtension
            let h = pagesHash(data: f.data, ext: ext)
            manifest[f.path] = h
            byHash[h] = (f.data, f.contentType)
        }

        progress("正在连接 Cloudflare…")
        // JWT 可能过期，失败时换新 JWT 重试一次（上传按哈希幂等）
        do {
            try await uploadAssets(byHash: byHash, allHashes: Array(manifest.values), config: config, progress: progress)
        } catch {
            try await uploadAssets(byHash: byHash, allHashes: Array(manifest.values), config: config, progress: progress)
        }

        progress("正在发布…")
        try await createDeployment(manifest: manifest, config: config)
        return manifest
    }

    private static func uploadAssets(byHash: [String: (data: Data, contentType: String)],
                                     allHashes: [String],
                                     config: CFPagesConfig,
                                     progress: @escaping (String) -> Void) async throws {
        let jwt = try await fetchUploadToken(config)
        let missing = try await checkMissing(hashes: Array(byHash.keys), jwt: jwt)
        for h in missing {
            guard let item = byHash[h] else { continue }
            progress("正在上传文件…")
            try await uploadAsset(hash: h, data: item.data, contentType: item.contentType, jwt: jwt)
        }
        try await upsertHashes(hashes: allHashes, jwt: jwt)
    }

    // MARK: - API 调用

    private static func fetchUploadToken(_ config: CFPagesConfig) async throws -> String {
        let url = URL(string: "\(apiBase)/accounts/\(config.accountId)/pages/projects/\(config.project)/upload-token")!
        var req = URLRequest(url: url)
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let json = try await sendJSON(req)
        guard let result = json["result"] as? [String: Any], let jwt = result["jwt"] as? String else {
            throw CFPagesError.badResponse("拿不到上传令牌，请检查 API Token 和项目名")
        }
        return jwt
    }

    private static func checkMissing(hashes: [String], jwt: String) async throws -> [String] {
        let url = URL(string: "\(apiBase)/pages/assets/check-missing")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["hashes": hashes])
        let json = try await sendJSON(req)
        return (json["result"] as? [String]) ?? []
    }

    private static func uploadAsset(hash: String, data: Data, contentType: String, jwt: String) async throws {
        let url = URL(string: "\(apiBase)/pages/assets/upload")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [[String: Any]] = [[
            "key": hash,
            "value": data.base64EncodedString(),
            "metadata": ["contentType": contentType],
            "base64": true
        ]]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        _ = try await sendJSON(req)
    }

    private static func upsertHashes(hashes: [String], jwt: String) async throws {
        let url = URL(string: "\(apiBase)/pages/assets/upsert-hashes")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["hashes": hashes])
        _ = try await sendJSON(req)
    }

    private static func createDeployment(manifest: [String: String], config: CFPagesConfig) async throws {
        let url = URL(string: "\(apiBase)/accounts/\(config.accountId)/pages/projects/\(config.project)/deployments")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let boundary = "SignApp-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let manifestJSON = String(data: try JSONSerialization.data(withJSONObject: manifest), encoding: .utf8) ?? "{}"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"manifest\"\r\n\r\n".utf8))
        body.append(Data(manifestJSON.utf8))
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"branch\"\r\n\r\n".utf8))
        body.append(Data("main\r\n".utf8))
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody = body
        _ = try await sendJSON(req)
    }

    private static func sendJSON(_ req: URLRequest) async throws -> [String: Any] {
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CFPagesError.badResponse("无响应")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let json = obj as? [String: Any] else {
            throw CFPagesError.badResponse("HTTP \(http.statusCode)")
        }
        if (json["success"] as? Bool) != true {
            var msg = "HTTP \(http.statusCode)"
            if let errs = json["errors"] as? [[String: Any]], let first = errs.first,
               let m = first["message"] as? String {
                msg = m
            }
            throw CFPagesError.api(msg)
        }
        return json
    }
}
