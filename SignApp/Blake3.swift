import Foundation

// MARK: - BLAKE3（纯 Swift 实现，用于 Cloudflare Pages 资产哈希）
// 哈希规则与 wrangler 一致：BLAKE3(base64(内容) + 扩展名) 的 hex 前 32 位

enum Blake3 {
    private static let IV: [UInt32] = [0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
                                       0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]
    private static let MSG_PERMUTATION: [Int] = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8]
    private static let CHUNK_START: UInt32 = 1 << 0
    private static let CHUNK_END: UInt32 = 1 << 1
    private static let PARENT: UInt32 = 1 << 2
    private static let ROOT: UInt32 = 1 << 3
    private static let CHUNK_LEN = 1024
    private static let BLOCK_LEN = 64

    static func hash(_ data: Data) -> Data {
        var hasher = Hasher()
        hasher.update([UInt8](data))
        return Data(hasher.finalize(32))
    }

    static func hashHex(_ data: Data) -> String {
        hash(data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 压缩函数

    private static func g(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ mx: UInt32, _ my: UInt32) {
        state[a] = state[a] &+ state[b] &+ mx
        state[d] = (state[d] ^ state[a]).rotatedRight(16)
        state[c] = state[c] &+ state[d]
        state[b] = (state[b] ^ state[c]).rotatedRight(12)
        state[a] = state[a] &+ state[b] &+ my
        state[d] = (state[d] ^ state[a]).rotatedRight(8)
        state[c] = state[c] &+ state[d]
        state[b] = (state[b] ^ state[c]).rotatedRight(7)
    }

    private static func round(_ state: inout [UInt32], _ m: [UInt32]) {
        g(&state, 0, 4, 8, 12, m[0], m[1])
        g(&state, 1, 5, 9, 13, m[2], m[3])
        g(&state, 2, 6, 10, 14, m[4], m[5])
        g(&state, 3, 7, 11, 15, m[6], m[7])
        g(&state, 0, 5, 10, 15, m[8], m[9])
        g(&state, 1, 6, 11, 12, m[10], m[11])
        g(&state, 2, 7, 8, 13, m[12], m[13])
        g(&state, 3, 4, 9, 14, m[14], m[15])
    }

    private static func permute(_ m: [UInt32]) -> [UInt32] {
        MSG_PERMUTATION.map { m[$0] }
    }

    private static func compress(cv: [UInt32], block: [UInt32], counter: UInt64, blockLen: UInt32, flags: UInt32) -> [UInt32] {
        var state: [UInt32] = [
            cv[0], cv[1], cv[2], cv[3], cv[4], cv[5], cv[6], cv[7],
            IV[0], IV[1], IV[2], IV[3],
            UInt32(truncatingIfNeeded: counter), UInt32(truncatingIfNeeded: counter >> 32),
            blockLen, flags
        ]
        var m = block
        for _ in 0..<6 {
            round(&state, m)
            m = permute(m)
        }
        round(&state, m)
        var out = [UInt32](repeating: 0, count: 16)
        for i in 0..<8 { out[i] = state[i] ^ state[i + 8] }
        for i in 0..<8 { out[i + 8] = state[i + 8] ^ cv[i] }
        return out
    }

    private static func wordsFromBlock(_ block: [UInt8]) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            let j = i * 4
            var w: UInt32 = 0
            for k in 0..<4 {
                let idx = j + k
                if idx < block.count {
                    w |= UInt32(block[idx]) << (8 * k)
                }
            }
            words[i] = w
        }
        return words
    }

    // MARK: 输出节点

    private struct Output {
        var inputCV: [UInt32]
        var blockWords: [UInt32]
        var counter: UInt64
        var blockLen: UInt32
        var flags: UInt32

        func chainingValue() -> [UInt32] {
            Array(compress(cv: inputCV, block: blockWords, counter: counter, blockLen: blockLen, flags: flags)[0..<8])
        }

        func rootBytes(_ n: Int) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(n + 64)
            var counter: UInt64 = 0
            while out.count < n {
                let words = compress(cv: inputCV, block: blockWords, counter: counter, blockLen: blockLen, flags: flags | ROOT)
                for w in words {
                    out.append(UInt8(truncatingIfNeeded: w))
                    out.append(UInt8(truncatingIfNeeded: w >> 8))
                    out.append(UInt8(truncatingIfNeeded: w >> 16))
                    out.append(UInt8(truncatingIfNeeded: w >> 24))
                }
                counter += 1
            }
            return Array(out[0..<n])
        }
    }

    private static func parentOutput(_ left: [UInt32], _ right: [UInt32], key: [UInt32], flags: UInt32) -> Output {
        Output(inputCV: key, blockWords: left + right, counter: 0, blockLen: UInt32(BLOCK_LEN), flags: flags | PARENT)
    }

    // MARK: Chunk 状态

    private struct ChunkState {
        var cv: [UInt32]
        var chunkCounter: UInt64
        var buf: [UInt8] = [UInt8](repeating: 0, count: BLOCK_LEN)
        var bufLen: Int = 0
        var blocksCompressed: Int = 0
        var flags: UInt32

        var len: Int { blocksCompressed * BLOCK_LEN + bufLen }

        mutating func update(_ input: [UInt8], from offset: Int, count: Int) {
            var pos = offset
            var remaining = count
            while remaining > 0 {
                if bufLen == BLOCK_LEN {
                    let words = wordsFromBlock(buf)
                    let flag: UInt32 = blocksCompressed == 0 ? CHUNK_START : 0
                    cv = Array(compress(cv: cv, block: words, counter: chunkCounter, blockLen: UInt32(BLOCK_LEN), flags: flags | flag)[0..<8])
                    blocksCompressed += 1
                    buf = [UInt8](repeating: 0, count: BLOCK_LEN)
                    bufLen = 0
                }
                let want = BLOCK_LEN - bufLen
                let take = min(want, remaining)
                for i in 0..<take {
                    buf[bufLen + i] = input[pos + i]
                }
                bufLen += take
                pos += take
                remaining -= take
            }
        }

        func output() -> Output {
            let words = wordsFromBlock(buf)
            let flag: UInt32 = blocksCompressed == 0 ? CHUNK_START : 0
            return Output(inputCV: cv, blockWords: words, counter: chunkCounter,
                          blockLen: UInt32(bufLen), flags: flags | flag | CHUNK_END)
        }
    }

    // MARK: Hasher

    private struct Hasher {
        var chunkState: ChunkState
        var cvStack: [[UInt32]] = []

        init() {
            chunkState = ChunkState(cv: IV, chunkCounter: 0, flags: 0)
        }

        mutating func update(_ input: [UInt8]) {
            var offset = 0
            while offset < input.count {
                if chunkState.len == CHUNK_LEN {
                    let totalChunks = chunkState.chunkCounter + 1
                    cvStack.append(chunkState.output().chainingValue())
                    var t = totalChunks
                    while t & 1 == 0 {
                        let right = cvStack.removeLast()
                        let left = cvStack.removeLast()
                        cvStack.append(parentOutput(left, right, key: IV, flags: 0).chainingValue())
                        t >>= 1
                    }
                    chunkState = ChunkState(cv: IV, chunkCounter: totalChunks, flags: 0)
                }
                let want = CHUNK_LEN - chunkState.len
                let take = min(want, input.count - offset)
                chunkState.update(input, from: offset, count: take)
                offset += take
            }
        }

        func finalize(_ outLen: Int) -> [UInt8] {
            var output = chunkState.output()
            var remaining = cvStack.count
            while remaining > 0 {
                remaining -= 1
                output = parentOutput(cvStack[remaining], output.chainingValue(), key: IV, flags: 0)
            }
            return output.rootBytes(outLen)
        }
    }
}

private extension UInt32 {
    func rotatedRight(_ n: UInt32) -> UInt32 {
        (self >> n) | (self << (32 - n))
    }
}
