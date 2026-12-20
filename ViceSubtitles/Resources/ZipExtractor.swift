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

/// 零依赖 ZIP 解压器：流式读取（FileHandle 分块）+ 系统 Compression
/// 框架流式 inflate，不引入 ZIPFoundation 等第三方包。
///
/// 警用包 police_pack.zip 为 1.87 GiB、解压约 2.1 GB，iPad mini 6
/// 只有 4 GB 内存，整包读入内存必然 OOM，故全程流式：
/// 只把尾部（EOCD 扫描）与中央目录读入内存，条目数据 1 MiB 分块
/// 读入、解压、写出，峰值内存约数 MB。
///
/// 支持范围：
/// - 压缩方法：stored（0）与 deflate（8，raw deflate）。
/// - ZIP64：EOCD64 定位 + 条目 extra field 中的 64 位尺寸/偏移
///   （大包可能启用 ZIP64，即使单文件 <4 GB）。
/// - 不支持：加密条目、bzip2/lzma 等其他方法 —— 遇到明确报错。
/// - 安全：拒绝绝对路径与 `..` 路径穿越（zip slip）。
enum ZipExtractor {
    private static let chunkSize = 1 << 20 // 1 MiB

    /// 解压 zip 文件到目标目录（不存在则创建），progress 回调 0...1
    /// （按已处理压缩字节占比）。
    static func extract(
        zipAt zipURL: URL,
        to destinationDirectory: URL,
        progress: ((Double) -> Void)? = nil
    ) throws {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let entries = try parseCentralDirectory(handle: handle, fileSize: fileSize)

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destinationPath = destinationDirectory.standardizedFileURL.path

        let totalCompressed = entries.reduce(UInt64(0)) { $0 + $1.compressedSize }
        var processed: UInt64 = 0
        for entry in entries {
            try extractEntry(
                entry, handle: handle,
                destinationDirectory: destinationDirectory,
                destinationPath: destinationPath
            ) { done in
                progress?(totalCompressed > 0
                    ? Double(processed + done) / Double(totalCompressed) : 1)
            }
            processed += entry.compressedSize
            progress?(totalCompressed > 0
                ? Double(processed) / Double(totalCompressed) : 1)
        }
    }

    /// 解压前完整性校验（V5）：中央目录可解析、每条目本地头在文件内、
    /// 数据范围不越界、压缩方法支持、无加密/不安全路径。
    /// 下载不完整（缺中央目录）或文件截断在此明确报错，
    /// 避免解压到一半才失败、或清掉旧包后才发现新包损坏。
    /// 返回 (条目数, 解压后总字节)。
    static func validate(zipAt zipURL: URL) throws -> (entries: Int, uncompressedBytes: UInt64) {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize > 22 else {
            throw ZipExtractorError.corruptedArchive("文件只有 \(fileSize) 字节，不是完整的 ZIP")
        }
        let entries = try parseCentralDirectory(handle: handle, fileSize: fileSize)
        guard !entries.isEmpty else {
            throw ZipExtractorError.corruptedArchive("压缩包内没有任何文件")
        }
        var totalUncompressed: UInt64 = 0
        for entry in entries {
            guard !entry.isEncrypted else {
                throw ZipExtractorError.unsupportedFeature("加密条目 \(entry.path)")
            }
            guard entry.method == 0 || entry.method == 8 else {
                throw ZipExtractorError.unsupportedFeature(
                    "压缩方法 \(entry.method)（\(entry.path)）")
            }
            guard !entry.path.hasPrefix("/"),
                  !entry.path.split(separator: "/").contains("..") else {
                throw ZipExtractorError.unsafePath(entry.path)
            }
            // 本地头 + 文件名/扩展字段 + 数据须完整落在文件内（截断检测）。
            guard entry.localHeaderOffset + 30 <= fileSize else {
                throw ZipExtractorError.corruptedArchive(
                    "条目数据不完整（文件可能未下载完）：\(entry.path)")
            }
            try handle.seek(toOffset: entry.localHeaderOffset)
            let header = [UInt8](try handle.read(upToCount: 30) ?? Data())
            guard header.count == 30,
                  Array(header[0..<4]) == [0x50, 0x4B, 0x03, 0x04] else {
                throw ZipExtractorError.corruptedArchive("本地文件头损坏：\(entry.path)")
            }
            let dataStart = entry.localHeaderOffset + 30
                + UInt64(readUInt16(header, at: 26))
                + UInt64(readUInt16(header, at: 28))
            guard dataStart + entry.compressedSize <= fileSize else {
                throw ZipExtractorError.corruptedArchive(
                    "条目数据不完整（文件可能未下载完）：\(entry.path)")
            }
            totalUncompressed += entry.uncompressedSize
        }
        return (entries.count, totalUncompressed)
    }

    // MARK: - 中央目录解析（含 ZIP64）

    private struct Entry {
        let path: String
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let isEncrypted: Bool
    }

    private static func parseCentralDirectory(
        handle: FileHandle, fileSize: UInt64
    ) throws -> [Entry] {
        // 读尾部最多 64KB+22 扫描 EOCD（PK\x05\x06）。
        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = [UInt8](try handle.read(upToCount: Int(tailLength)) ?? Data())
        var eocdIndex: Int?
        if tail.count >= 22 {
            var index = tail.count - 22
            while index >= 0 {
                if Array(tail[index..<(index + 4)]) == [0x50, 0x4B, 0x05, 0x06] {
                    eocdIndex = index
                    break
                }
                index -= 1
            }
        }
        guard let eocdIndex else {
            throw ZipExtractorError.corruptedArchive("找不到中央目录（不是有效的 ZIP 文件）")
        }

        var totalEntries = UInt64(readUInt16(tail, at: eocdIndex + 10))
        var centralOffset = UInt64(readUInt32(tail, at: eocdIndex + 16))
        var centralSize = UInt64(readUInt32(tail, at: eocdIndex + 12))

        // ZIP64：EOCD 中任一字段为哨兵值时，读 EOCD64 locator + record。
        if totalEntries == 0xFFFF || centralOffset == 0xFFFF_FFFF
            || centralSize == 0xFFFF_FFFF {
            let eocdFileOffset = fileSize - tailLength + UInt64(eocdIndex)
            guard eocdFileOffset >= 20 else {
                throw ZipExtractorError.corruptedArchive("ZIP64 定位记录缺失")
            }
            try handle.seek(toOffset: eocdFileOffset - 20)
            let locator = [UInt8](try handle.read(upToCount: 20) ?? Data())
            guard locator.count == 20,
                  Array(locator[0..<4]) == [0x50, 0x4B, 0x06, 0x07] else {
                throw ZipExtractorError.corruptedArchive("ZIP64 定位记录损坏")
            }
            let eocd64Offset = readUInt64(locator, at: 8)
            try handle.seek(toOffset: eocd64Offset)
            let record = [UInt8](try handle.read(upToCount: 56) ?? Data())
            guard record.count >= 56,
                  Array(record[0..<4]) == [0x50, 0x4B, 0x06, 0x06] else {
                throw ZipExtractorError.corruptedArchive("ZIP64 中央目录记录损坏")
            }
            totalEntries = readUInt64(record, at: 32)
            centralSize = readUInt64(record, at: 40)
            centralOffset = readUInt64(record, at: 48)
        }

        guard centralOffset + centralSize <= fileSize, centralSize < 64 << 20 else {
            throw ZipExtractorError.corruptedArchive("中央目录越界")
        }
        try handle.seek(toOffset: centralOffset)
        let central = [UInt8](try handle.read(upToCount: Int(centralSize)) ?? Data())
        guard UInt64(central.count) == centralSize else {
            throw ZipExtractorError.corruptedArchive("中央目录读取不完整")
        }

        var entries: [Entry] = []
        var offset = 0
        for _ in 0..<totalEntries {
            guard offset + 46 <= central.count,
                  Array(central[offset..<(offset + 4)]) == [0x50, 0x4B, 0x01, 0x02] else {
                throw ZipExtractorError.corruptedArchive("中央目录条目损坏")
            }
            let flags = readUInt16(central, at: offset + 8)
            let method = readUInt16(central, at: offset + 10)
            var compressedSize = UInt64(readUInt32(central, at: offset + 20))
            var uncompressedSize = UInt64(readUInt32(central, at: offset + 24))
            let nameLength = Int(readUInt16(central, at: offset + 28))
            let extraLength = Int(readUInt16(central, at: offset + 30))
            let commentLength = Int(readUInt16(central, at: offset + 32))
            var localHeaderOffset = UInt64(readUInt32(central, at: offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLength + extraLength <= central.count else {
                throw ZipExtractorError.corruptedArchive("条目文件名越界")
            }
            let path = String(
                decoding: central[nameStart..<(nameStart + nameLength)], as: UTF8.self)

            // ZIP64 extra field（0x0001）：哨兵字段按 uncompressed、
            // compressed、localHeaderOffset 顺序以 8 字节出现。
            if uncompressedSize == 0xFFFF_FFFF || compressedSize == 0xFFFF_FFFF
                || localHeaderOffset == 0xFFFF_FFFF {
                var extraOffset = nameStart + nameLength
                let extraEnd = extraOffset + extraLength
                var found = false
                while extraOffset + 4 <= extraEnd {
                    let tag = readUInt16(central, at: extraOffset)
                    let size = Int(readUInt16(central, at: extraOffset + 2))
                    if tag == 0x0001 {
                        var cursor = extraOffset + 4
                        if uncompressedSize == 0xFFFF_FFFF {
                            uncompressedSize = readUInt64(central, at: cursor); cursor += 8
                        }
                        if compressedSize == 0xFFFF_FFFF {
                            compressedSize = readUInt64(central, at: cursor); cursor += 8
                        }
                        if localHeaderOffset == 0xFFFF_FFFF {
                            localHeaderOffset = readUInt64(central, at: cursor)
                        }
                        found = true
                        break
                    }
                    extraOffset += 4 + size
                }
                guard found else {
                    throw ZipExtractorError.corruptedArchive("ZIP64 条目缺少扩展字段：\(path)")
                }
            }

            entries.append(Entry(
                path: path, method: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localHeaderOffset,
                isEncrypted: flags & 0x1 != 0
            ))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    // MARK: - 单条目流式解压

    private static func extractEntry(
        _ entry: Entry,
        handle: FileHandle,
        destinationDirectory: URL,
        destinationPath: String,
        onProgress: (UInt64) -> Void
    ) throws {
        guard !entry.isEncrypted else {
            throw ZipExtractorError.unsupportedFeature("加密条目 \(entry.path)")
        }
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

        // 本地文件头之后才是数据，文件名/扩展字段长度以本地头为准。
        try handle.seek(toOffset: entry.localHeaderOffset)
        let localHeader = [UInt8](try handle.read(upToCount: 30) ?? Data())
        guard localHeader.count == 30,
              Array(localHeader[0..<4]) == [0x50, 0x4B, 0x03, 0x04] else {
            throw ZipExtractorError.corruptedArchive("本地文件头损坏：\(entry.path)")
        }
        let localNameLength = UInt64(readUInt16(localHeader, at: 26))
        let localExtraLength = UInt64(readUInt16(localHeader, at: 28))
        try handle.seek(
            toOffset: entry.localHeaderOffset + 30 + localNameLength + localExtraLength)

        _ = fileManager.createFile(atPath: targetURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: targetURL)
        defer { try? output.close() }

        var remaining = entry.compressedSize
        var written: UInt64 = 0
        switch entry.method {
        case 0: // stored：分块拷贝
            while remaining > 0 {
                // autoreleasepool 防大文件分块 Data 累积涨内存（V4 防闪退）。
                try autoreleasepool {
                    let want = Int(min(UInt64(chunkSize), remaining))
                    guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                        throw ZipExtractorError.corruptedArchive("条目数据不完整：\(entry.path)")
                    }
                    try output.write(contentsOf: chunk)
                    remaining -= UInt64(chunk.count)
                    written += UInt64(chunk.count)
                    onProgress(entry.compressedSize - remaining)
                }
            }
        case 8: // deflate：Compression 流式解码
            written = try inflateStream(
                handle: handle, compressedSize: entry.compressedSize,
                output: output, path: entry.path, onProgress: onProgress)
        default:
            throw ZipExtractorError.unsupportedFeature(
                "压缩方法 \(entry.method)（\(entry.path)）")
        }
        guard written == entry.uncompressedSize else {
            throw ZipExtractorError.inflateFailed(entry.path)
        }
    }

    /// raw deflate 流式解压（COMPRESSION_ZLIB 实际处理 raw deflate）。
    private static func inflateStream(
        handle: FileHandle,
        compressedSize: UInt64,
        output: FileHandle,
        path: String,
        onProgress: (UInt64) -> Void
    ) throws -> UInt64 {
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        dummy.initialize(to: 0)
        defer { dummy.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummy, dst_size: 0, src_ptr: UnsafePointer(dummy), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            == COMPRESSION_STATUS_OK else {
            throw ZipExtractorError.inflateFailed(path)
        }
        defer { compression_stream_destroy(&stream) }

        var remaining = compressedSize
        var written: UInt64 = 0
        var inputBuffer: [UInt8] = []
        var outputBuffer = [UInt8](repeating: 0, count: chunkSize)
        var finished = false
        while !finished {
            if stream.src_size == 0, remaining > 0 {
                let want = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                    throw ZipExtractorError.corruptedArchive("条目数据不完整：\(path)")
                }
                inputBuffer = [UInt8](chunk)
                remaining -= UInt64(chunk.count)
                onProgress(compressedSize - remaining)
            }
            let flags: Int32 = remaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status: compression_status = inputBuffer.withUnsafeMutableBufferPointer { src in
                outputBuffer.withUnsafeMutableBufferPointer { dst in
                    stream.src_ptr = UnsafePointer(src.baseAddress ?? dummy)
                    stream.src_size = src.count
                    stream.dst_ptr = dst.baseAddress ?? dummy
                    stream.dst_size = dst.count
                    return compression_stream_process(&stream, flags)
                }
            }
            let produced = chunkSize - stream.dst_size
            if produced > 0 {
                try autoreleasepool {
                    try output.write(contentsOf: Data(outputBuffer[0..<produced]))
                }
                written += UInt64(produced)
            }
            // 未消费输入保留到下一轮（src_size 为剩余量，指针已前移）。
            if stream.src_size > 0 {
                inputBuffer = Array(UnsafeBufferPointer(
                    start: stream.src_ptr, count: stream.src_size))
            } else {
                inputBuffer = []
            }
            switch status {
            case COMPRESSION_STATUS_OK:
                if remaining == 0, stream.src_size == 0, produced == 0 {
                    throw ZipExtractorError.inflateFailed(path)
                }
            case COMPRESSION_STATUS_END:
                finished = true
            default:
                throw ZipExtractorError.inflateFailed(path)
            }
        }
        return written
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

    private static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(readUInt32(bytes, at: offset))
            | (UInt64(readUInt32(bytes, at: offset + 4)) << 32)
    }
}
