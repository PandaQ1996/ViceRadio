import Compression
import Foundation

enum ZipExtractorError: LocalizedError {
    case corruptedArchive(String)
    case unsupportedFeature(String)
    case unsafePath(String)
    case inflateFailed(String)

    var errorDescription: String? {
        switch self {
        case .corruptedArchive(let detail):
            return "压缩包损坏：\(detail)"
        case .unsupportedFeature(let detail):
            return "不支持的压缩特性：\(detail)"
        case .unsafePath(let path):
            return "压缩包内含不安全路径，已拒绝解压：\(path)"
        case .inflateFailed(let path):
            return "解压失败：\(path)"
        }
    }
}

/// 零依赖 ZIP 解压器：手动解析中央目录 + 系统 Compression 框架 inflate。
/// 不引入 ZIPFoundation 等第三方包，避免包管理与未签名 IPA 打包复杂度。
///
/// 支持范围（资源包场景足够）：
/// - 压缩方法：stored（0）与 deflate（8，ZIP 内为 raw deflate，
///   与 Compression 框架 COMPRESSION_ZLIB 的实际格式一致）
/// - 不支持：ZIP64、加密条目、bzip2/lzma 等其他方法 —— 遇到明确报错。
///   base_packs.zip 已实测（2026-12-20）：9 条目全 deflate、无 ZIP64、
///   无加密、最大单文件 75,944,460 B，本解压器可完整处理。
///   警用包 police_pack.zip（1.87 GiB）二期启用前需另行验证其打包方式。
/// - 安全：拒绝绝对路径与 `..` 路径穿越（zip slip）。
enum ZipExtractor {
    /// 解压 zip 文件到目标目录（不存在则创建），progress 回调 0...1。
    static func extract(
        zipAt zipURL: URL,
        to destinationDirectory: URL,
        progress: ((Double) -> Void)? = nil
    ) throws {
        let data = try Data(contentsOf: zipURL)
        let bytes = [UInt8](data)
        let entries = try parseCentralDirectory(bytes: bytes)

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destinationPath = destinationDirectory.standardizedFileURL.path

        for (index, entry) in entries.enumerated() {
            try extractEntry(entry, bytes: bytes, destinationDirectory: destinationDirectory, destinationPath: destinationPath)
            progress?(Double(index + 1) / Double(max(entries.count, 1)))
        }
    }

    // MARK: - 中央目录解析

    private struct Entry {
        let path: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
        let isEncrypted: Bool
    }

    private static func parseCentralDirectory(bytes: [UInt8]) throws -> [Entry] {
        // 定位 End Of Central Directory 记录（签名 PK\x05\x06），
        // 从文件尾向前扫描（注释最长 64KB）。
        let eocdSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        let scanLowerBound = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        if bytes.count >= 22 {
            var index = bytes.count - 22
            while index >= scanLowerBound {
                if Array(bytes[index..<(index + 4)]) == eocdSignature {
                    eocdOffset = index
                    break
                }
                index -= 1
            }
        }
        guard let eocdOffset else {
            throw ZipExtractorError.corruptedArchive("找不到中央目录（不是有效的 ZIP 文件）")
        }

        let totalEntries = Int(readUInt16(bytes, at: eocdOffset + 10))
        let centralDirectoryOffset = Int(readUInt32(bytes, at: eocdOffset + 16))
        guard totalEntries != 0xFFFF, centralDirectoryOffset != 0xFFFF_FFFF else {
            throw ZipExtractorError.unsupportedFeature("ZIP64")
        }

        var entries: [Entry] = []
        var offset = centralDirectoryOffset
        for _ in 0..<totalEntries {
            guard offset + 46 <= bytes.count,
                  Array(bytes[offset..<(offset + 4)]) == [0x50, 0x4B, 0x01, 0x02] else {
                throw ZipExtractorError.corruptedArchive("中央目录条目损坏")
            }
            let flags = readUInt16(bytes, at: offset + 8)
            let method = readUInt16(bytes, at: offset + 10)
            let compressedSize = Int(readUInt32(bytes, at: offset + 20))
            let uncompressedSize = Int(readUInt32(bytes, at: offset + 24))
            let nameLength = Int(readUInt16(bytes, at: offset + 28))
            let extraLength = Int(readUInt16(bytes, at: offset + 30))
            let commentLength = Int(readUInt16(bytes, at: offset + 32))
            let localHeaderOffset = Int(readUInt32(bytes, at: offset + 42))
            guard compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF,
                  localHeaderOffset != 0xFFFF_FFFF else {
                throw ZipExtractorError.unsupportedFeature("ZIP64 条目")
            }
            let nameStart = offset + 46
            guard nameStart + nameLength <= bytes.count else {
                throw ZipExtractorError.corruptedArchive("条目文件名越界")
            }
            let nameBytes = Array(bytes[nameStart..<(nameStart + nameLength)])
            let path = String(decoding: nameBytes, as: UTF8.self)

            entries.append(Entry(
                path: path,
                method: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localHeaderOffset,
                isEncrypted: flags & 0x1 != 0
            ))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    // MARK: - 单条目解压

    private static func extractEntry(
        _ entry: Entry,
        bytes: [UInt8],
        destinationDirectory: URL,
        destinationPath: String
    ) throws {
        guard !entry.isEncrypted else {
            throw ZipExtractorError.unsupportedFeature("加密条目 \(entry.path)")
        }
        // 路径安全校验：拒绝绝对路径与 .. 穿越。
        guard !entry.path.hasPrefix("/"),
              !entry.path.split(separator: "/").contains("..") else {
            throw ZipExtractorError.unsafePath(entry.path)
        }

        let fileManager = FileManager.default
        let targetURL = destinationDirectory.appendingPathComponent(entry.path)
        guard targetURL.standardizedFileURL.path.hasPrefix(destinationPath) else {
            throw ZipExtractorError.unsafePath(entry.path)
        }

        if entry.path.hasSuffix("/") {
            try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            return
        }
        try fileManager.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // 本地文件头（签名 PK\x03\x04）之后才是数据，文件名/扩展字段长度
        // 以本地头为准（可能与中央目录不同）。
        let localOffset = entry.localHeaderOffset
        guard localOffset + 30 <= bytes.count,
              Array(bytes[localOffset..<(localOffset + 4)]) == [0x50, 0x4B, 0x03, 0x04] else {
            throw ZipExtractorError.corruptedArchive("本地文件头损坏：\(entry.path)")
        }
        let localNameLength = Int(readUInt16(bytes, at: localOffset + 26))
        let localExtraLength = Int(readUInt16(bytes, at: localOffset + 28))
        let dataStart = localOffset + 30 + localNameLength + localExtraLength
        let dataEnd = dataStart + entry.compressedSize
        guard dataStart >= 0, dataEnd <= bytes.count else {
            throw ZipExtractorError.corruptedArchive("条目数据越界：\(entry.path)")
        }
        let compressed = Array(bytes[dataStart..<dataEnd])

        let uncompressed: [UInt8]
        switch entry.method {
        case 0:
            uncompressed = compressed
        case 8:
            uncompressed = try inflate(compressed, expectedSize: entry.uncompressedSize, path: entry.path)
        default:
            throw ZipExtractorError.unsupportedFeature("压缩方法 \(entry.method)（\(entry.path)）")
        }
        guard uncompressed.count == entry.uncompressedSize else {
            throw ZipExtractorError.inflateFailed(entry.path)
        }
        try Data(uncompressed).write(to: targetURL, options: .atomic)
    }

    /// raw deflate 解压。Compression 框架的 COMPRESSION_ZLIB 实际处理
    /// raw deflate 流（无 zlib 头尾），与 ZIP deflate 条目格式一致。
    private static func inflate(_ compressed: [UInt8], expectedSize: Int, path: String) throws -> [UInt8] {
        if expectedSize == 0 {
            return []
        }
        var destination = [UInt8](repeating: 0, count: expectedSize)
        let decodedCount = destination.withUnsafeMutableBufferPointer { destinationBuffer in
            compressed.withUnsafeBufferPointer { sourceBuffer in
                compression_decode_buffer(
                    destinationBuffer.baseAddress!,
                    destinationBuffer.count,
                    sourceBuffer.baseAddress!,
                    sourceBuffer.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize else {
            throw ZipExtractorError.inflateFailed(path)
        }
        return destination
    }

    // MARK: - 小端读取

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
