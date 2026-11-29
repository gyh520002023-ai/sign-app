import Foundation
import Compression

/// 极简 ZIP 读写（解压 IPA / 重新打包 IPA）
enum ZipHelper {

    enum ZipError: Error {
        case invalidArchive
        case unsupportedMethod(Int)
        case inflateFailed
        case deflateFailed
    }

    // MARK: - CRC32

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Deflate / Inflate（Compression 框架，raw deflate）

    static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        if data.isEmpty { return Data() }
        var output = Data()
        let chunkSize = 64 * 1024
        let dstPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstPtr.deallocate() }

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var stream = compression_stream(
                dst_ptr: dstPtr, dst_size: chunkSize,
                src_ptr: base.assumingMemoryBound(to: UInt8.self), src_size: data.count,
                state: nil)
            var status = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard status == COMPRESSION_STATUS_OK else { throw ZipError.inflateFailed }
            // init 会清掉 src 字段，必须在 init 之后重新设置
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = data.count
            defer { compression_stream_destroy(&stream) }
            var noProgress = 0
            repeat {
                stream.dst_ptr = dstPtr
                stream.dst_size = chunkSize
                let srcBefore = stream.src_size
                status = compression_stream_process(&stream, 0)
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(dstPtr, count: produced)
                }
                if status == COMPRESSION_STATUS_ERROR { throw ZipError.inflateFailed }
                if produced == 0 && stream.src_size == srcBefore {
                    noProgress += 1
                    if noProgress > 3 { throw ZipError.inflateFailed }
                } else {
                    noProgress = 0
                }
                if expectedSize > 0 && output.count > expectedSize + 1024 * 1024 {
                    throw ZipError.inflateFailed
                }
            } while status != COMPRESSION_STATUS_END
        }
        return output
    }

    static func deflate(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        var output = Data()
        let chunkSize = 64 * 1024
        let dstPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstPtr.deallocate() }

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var stream = compression_stream(
                dst_ptr: dstPtr, dst_size: chunkSize,
                src_ptr: base.assumingMemoryBound(to: UInt8.self), src_size: data.count,
                state: nil)
            var status = compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
            guard status == COMPRESSION_STATUS_OK else { throw ZipError.deflateFailed }
            // init 会清掉 src 字段，必须在 init 之后重新设置
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = data.count
            defer { compression_stream_destroy(&stream) }
            var noProgress = 0
            repeat {
                stream.dst_ptr = dstPtr
                stream.dst_size = chunkSize
                let srcBefore = stream.src_size
                status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(dstPtr, count: produced)
                }
                if status == COMPRESSION_STATUS_ERROR { throw ZipError.deflateFailed }
                if produced == 0 && stream.src_size == srcBefore {
                    noProgress += 1
                    if noProgress > 3 { throw ZipError.deflateFailed }
                } else {
                    noProgress = 0
                }
            } while status != COMPRESSION_STATUS_END
        }
        return output
    }

    // MARK: - 解压

    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    static func entries(of data: Data) throws -> [Entry] {
        // 找 EOCD
        guard data.count >= 22 else { throw ZipError.invalidArchive }
        var eocdOffset: Int? = nil
        let searchStart = max(0, data.count - 22 - 65536)
        var i = data.count - 22
        while i >= searchStart {
            if data.u32(at: i) == 0x06054b50 { eocdOffset = i; break }
            i -= 1
        }
        guard let eocd = eocdOffset else { throw ZipError.invalidArchive }
        let total = Int(data.u16(at: eocd + 10))
        let cdOffset = Int(data.u32(at: eocd + 16))

        var result: [Entry] = []
        var p = cdOffset
        for _ in 0..<total {
            guard p + 46 <= data.count, data.u32(at: p) == 0x02014b50 else { throw ZipError.invalidArchive }
            let method = data.u16(at: p + 10)
            let compSize = Int(data.u32(at: p + 20))
            let uncompSize = Int(data.u32(at: p + 24))
            let nameLen = Int(data.u16(at: p + 28))
            let extraLen = Int(data.u16(at: p + 30))
            let commentLen = Int(data.u16(at: p + 32))
            let localOffset = Int(data.u32(at: p + 42))
            let nameData = data.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            result.append(Entry(name: name, method: method, compressedSize: compSize,
                                uncompressedSize: uncompSize, localHeaderOffset: localOffset))
            p += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    static func extract(_ data: Data, to destDir: URL) throws {
        let fm = FileManager.default
        for entry in try entries(of: data) {
            let outURL = destDir.appendingPathComponent(entry.name)
            if entry.isDirectory {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let p = entry.localHeaderOffset
            guard p + 30 <= data.count, data.u32(at: p) == 0x04034b50 else { throw ZipError.invalidArchive }
            let nameLen = Int(data.u16(at: p + 26))
            let extraLen = Int(data.u16(at: p + 28))
            let dataStart = p + 30 + nameLen + extraLen
            let compData = data.subdata(in: dataStart..<(dataStart + entry.compressedSize))
            let fileData: Data
            switch entry.method {
            case 0: fileData = compData
            case 8: fileData = try inflate(compData, expectedSize: entry.uncompressedSize)
            default: throw ZipError.unsupportedMethod(Int(entry.method))
            }
            try fileData.write(to: outURL)
        }
    }

    // MARK: - 打包

    /// 把目录（内容为 Payload/...）打包成 zip 数据
    static func zip(directory root: URL) throws -> Data {
        let fm = FileManager.default
        var files: [(rel: String, url: URL, isDir: Bool)] = []
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in en {
                let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                files.append((rel, url, isDir))
            }
        }
        files.sort { $0.rel < $1.rel }

        var out = Data()
        var central = Data()
        for f in files {
            let name = f.isDir ? f.rel + "/" : f.rel
            let nameData = Data(name.utf8)
            let rawData = f.isDir ? Data() : (try Data(contentsOf: f.url))
            let crc = crc32(rawData)
            let compData = f.isDir ? Data() : (try deflate(rawData))
            let method: UInt16 = f.isDir ? 0 : 8
            let offset = out.count

            // Local header
            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20))
            out.appendLE(UInt16(0x0800))
            out.appendLE(method)
            out.appendLE(UInt16(0)) // time
            out.appendLE(UInt16(0x21)) // date 1980-01-01
            out.appendLE(crc)
            out.appendLE(UInt32(compData.count))
            out.appendLE(UInt32(rawData.count))
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))
            out.append(nameData)
            out.append(compData)

            // Central directory
            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(UInt32(compData.count))
            central.appendLE(UInt32(rawData.count))
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0)) // extra
            central.appendLE(UInt16(0)) // comment
            central.appendLE(UInt16(0)) // disk
            central.appendLE(UInt16(0)) // internal attrs
            central.appendLE(UInt32(f.isDir ? 0x10 : 0)) // external attrs
            central.appendLE(UInt32(offset))
            central.append(nameData)
        }
        let cdOffset = out.count
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(files.count))
        out.appendLE(UInt16(files.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(UInt32(cdOffset))
        out.appendLE(UInt16(0))
        return out
    }
}

extension Data {
    func u16(at offset: Int) -> UInt16 {
        let lo = UInt16(self[offset])
        let hi = UInt16(self[offset + 1])
        return lo | (hi << 8)
    }
    func u32(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[offset])
        let b1 = UInt32(self[offset + 1])
        let b2 = UInt32(self[offset + 2])
        let b3 = UInt32(self[offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8((v >> 8) & 0xFF))
    }
    mutating func appendLE(_ v: UInt32) {
        append(UInt8(v & 0xFF))
        append(UInt8((v >> 8) & 0xFF))
        append(UInt8((v >> 16) & 0xFF))
        append(UInt8((v >> 24) & 0xFF))
    }
}
