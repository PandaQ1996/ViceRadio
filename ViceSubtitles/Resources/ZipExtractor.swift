import Compression
import Darwin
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
        case .inflateFailed(let detail):
            // detail 已含 path/method/尺寸/inLen/consumed/produced/written
            // 字段（见 inflateStream），日志与界面提示共用同一份。
            return "解压失败：\(detail)"
        }
    }
}

/// 零依赖 ZIP 解压器：流式读取（FileHandle 分块）+ 系统 Compression
/// 框架流式 inflate，不引入 ZIPFoundation 等第三方包。
///
/// 警用包 police_pack.zip 为 1.83 GiB、解压约 2.22 GB，iPad mini 6
/// 只有 4 GB 内存，整包读入内存必然 OOM，故全程流式：
/// 只把尾部（EOCD 扫描）与中央目录读入内存，条目数据 1 MiB 分块
/// 读入、解压、写出，峰值内存约数 MB。
/// inflate 用固定分配的 src/dst 缓冲区（0.1.10 修复：旧实现每轮
/// 用 Swift Array 重建未消费输入并在 withUnsafeMutableBufferPointer
/// 闭包外复用 stream.src_ptr，真机 .ips 证实 memmove 越界崩溃）。
///
/// 支持范围：
/// - 压缩方法：stored（0）与 deflate（8，raw deflate）。
/// - ZIP64：EOCD64 定位 + 条目 extra field 中的 64 位尺寸/偏移
///   （大包可能启用 ZIP64，即使单文件 <4 GB）。
/// - 不支持：加密条目、bzip2/lzma 等其他方法 —— 遇到明确报错。
/// - 安全：拒绝绝对路径与 `..` 路径穿越（zip slip）。
enum ZipExtractor {
    private static let chunkSize = 512 << 10 // 512 KiB（P1：减小单块内存与回调频率）

    /// 解压 zip 文件到目标目录（不存在则创建），progress 回调 0...1
    /// （按已处理压缩字节占比）。
    static func extract(
        zipAt zipURL: URL,
        to destinationDirectory: URL,
        progress: ((Double) -> Void)? = nil,
        checkpoint: ((String) -> Void)? = nil
    ) throws {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let entries = try parseCentralDirectory(handle: handle, fileSize: fileSize)

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destinationPath = destinationDirectory.standardizedFileURL.path

        var totalCompressed: UInt64 = 0
        for entry in entries {
            let (sum, overflow) = totalCompressed
                .addingReportingOverflow(entry.compressedSize)
            guard !overflow else {
                throw ZipExtractorError.corruptedArchive("压缩总大小溢出")
            }
            totalCompressed = sum
        }
        var processed: UInt64 = 0
        var nextCheckpoint: UInt64 = 64 << 20
        for (index, entry) in entries.enumerated() {
            checkpoint?("解压条目 \(index + 1)/\(entries.count) 开始：\(entry.path)"
                + "（压缩 \(entry.compressedSize) 字节，解压 \(entry.uncompressedSize) 字节，"
                + "方法 \(entry.method)）")
            try extractEntry(
                entry, handle: handle, fileSize: fileSize,
                destinationDirectory: destinationDirectory,
                destinationPath: destinationPath
            ) { done in
                let totalDone = processed + done
                if totalDone >= nextCheckpoint {
                    checkpoint?("解压检查点：已处理压缩字节 \(totalDone)/\(totalCompressed)"
                        + "（当前条目 \(entry.path)）")
                    while nextCheckpoint <= totalDone {
                        nextCheckpoint += 64 << 20
                    }
                }
                progress?(totalCompressed > 0
                    ? Double(totalDone) / Double(totalCompressed) : 1)
            }
            processed += entry.compressedSize
            checkpoint?("解压条目 \(index + 1)/\(entries.count) 完成：\(entry.path)"
                + "（累计压缩字节 \(processed)/\(totalCompressed)）")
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
            // 本地头与中央目录一致性（方法/文件名/尺寸/CRC，含
            // ZIP64 extra 与 data descriptor 情形）+ 数据范围不
            // 越界，统一由 verifyLocalHeader 校验（截断检测）。
            _ = try verifyLocalHeader(entry, handle: handle, fileSize: fileSize)
            let (sum, overflow) = totalUncompressed
                .addingReportingOverflow(entry.uncompressedSize)
            guard !overflow else {
                throw ZipExtractorError.corruptedArchive("解压总大小溢出")
            }
            totalUncompressed = sum
        }
        return (entries.count, totalUncompressed)
    }

    // MARK: - 中央目录解析（含 ZIP64）

    private struct Entry {
        let path: String
        let method: UInt16
        let flags: UInt16
        let crc32: UInt32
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

        guard centralOffset <= fileSize,
              centralSize <= fileSize - centralOffset,
              centralSize < 64 << 20 else {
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
                        let fieldEnd = min(extraEnd, extraOffset + 4 + size)
                        func readZip64Field() throws -> UInt64 {
                            guard cursor + 8 <= fieldEnd,
                                  cursor + 8 <= central.count else {
                                throw ZipExtractorError.corruptedArchive(
                                    "ZIP64 扩展字段截断：\(path)")
                            }
                            defer { cursor += 8 }
                            return readUInt64(central, at: cursor)
                        }
                        if uncompressedSize == 0xFFFF_FFFF {
                            uncompressedSize = try readZip64Field()
                        }
                        if compressedSize == 0xFFFF_FFFF {
                            compressedSize = try readZip64Field()
                        }
                        if localHeaderOffset == 0xFFFF_FFFF {
                            localHeaderOffset = try readZip64Field()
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
                path: path, method: method, flags: flags,
                crc32: readUInt32(central, at: offset + 16),
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localHeaderOffset,
                isEncrypted: flags & 0x1 != 0
            ))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// 本地文件头与中央目录一致性校验（0.1.11 遗留项）：方法、
    /// 加密位、文件名、压缩/解压尺寸、CRC 逐项比对，本地头
    /// ZIP64 extra（0x0001，顺序 uncompressed、compressed）
    /// 解析哨兵尺寸；data descriptor（flags bit3）时本地尺寸
    /// 可为 0，非 0 时仍须与中央目录相等。任一不符按损坏包
    /// 报错（带本地/中央两组数值），避免按中央目录尺寸盲读
    /// 数据区、解压到一半才以 inflate 失败收场。返回数据起始偏移。
    private static func verifyLocalHeader(
        _ entry: Entry, handle: FileHandle, fileSize: UInt64
    ) throws -> UInt64 {
        guard entry.localHeaderOffset <= fileSize,
              fileSize - entry.localHeaderOffset >= 30 else {
            throw ZipExtractorError.corruptedArchive(
                "条目数据不完整（文件可能未下载完）：\(entry.path)")
        }
        try handle.seek(toOffset: entry.localHeaderOffset)
        let header = [UInt8](try handle.read(upToCount: 30) ?? Data())
        guard header.count == 30,
              Array(header[0..<4]) == [0x50, 0x4B, 0x03, 0x04] else {
            throw ZipExtractorError.corruptedArchive("本地文件头损坏：\(entry.path)")
        }
        let localFlags = readUInt16(header, at: 6)
        let localMethod = readUInt16(header, at: 8)
        guard localMethod == entry.method else {
            throw ZipExtractorError.corruptedArchive(
                "本地头方法与中央目录不符：\(entry.path)"
                + "（本地 \(localMethod)/中央 \(entry.method)）")
        }
        guard (localFlags & 0x1 != 0) == entry.isEncrypted else {
            throw ZipExtractorError.corruptedArchive(
                "本地头加密位与中央目录不符：\(entry.path)"
                + "（本地 flags \(localFlags)/中央 flags \(entry.flags)）")
        }
        let localCRC = readUInt32(header, at: 14)
        if localCRC != 0, entry.crc32 != 0, localCRC != entry.crc32 {
            throw ZipExtractorError.corruptedArchive(
                "本地头 CRC 与中央目录不符：\(entry.path)"
                + "（本地 \(localCRC)/中央 \(entry.crc32)）")
        }
        var localCompressed = UInt64(readUInt32(header, at: 18))
        var localUncompressed = UInt64(readUInt32(header, at: 22))
        let nameLength = Int(readUInt16(header, at: 26))
        let extraLength = Int(readUInt16(header, at: 28))
        let headerBytes = 30 + UInt64(nameLength) + UInt64(extraLength)
        guard headerBytes <= fileSize - entry.localHeaderOffset else {
            throw ZipExtractorError.corruptedArchive(
                "条目数据不完整（文件可能未下载完）：\(entry.path)")
        }
        let nameExtra = [UInt8](
            try handle.read(upToCount: nameLength + extraLength) ?? Data())
        guard nameExtra.count == nameLength + extraLength else {
            throw ZipExtractorError.corruptedArchive(
                "条目数据不完整（文件可能未下载完）：\(entry.path)")
        }
        let localName = String(
            decoding: nameExtra[0..<nameLength], as: UTF8.self)
        guard localName == entry.path else {
            throw ZipExtractorError.corruptedArchive(
                "本地头文件名与中央目录不符：本地 \(localName)/中央 \(entry.path)")
        }
        // 本地 ZIP64 extra：哨兵尺寸在此按 uncompressed、
        // compressed 顺序以 8 字节出现（与中央目录规则相同）。
        if localUncompressed == 0xFFFF_FFFF || localCompressed == 0xFFFF_FFFF {
            var extraOffset = nameLength
            let extraEnd = nameLength + extraLength
            var found = false
            while extraOffset + 4 <= extraEnd {
                let tag = readUInt16(nameExtra, at: extraOffset)
                let size = Int(readUInt16(nameExtra, at: extraOffset + 2))
                if tag == 0x0001 {
                    var cursor = extraOffset + 4
                    let fieldEnd = min(extraEnd, extraOffset + 4 + size)
                    func readZip64Field() throws -> UInt64 {
                        guard cursor + 8 <= fieldEnd else {
                            throw ZipExtractorError.corruptedArchive(
                                "本地头 ZIP64 扩展字段截断：\(entry.path)")
                        }
                        defer { cursor += 8 }
                        return readUInt64(nameExtra, at: cursor)
                    }
                    // 本地头 ZIP64 extra 与中央目录不同：部分
                    // 写入器即使只有一个哨兵字段也同时写
                    // uncompressed+compressed 两值（16 字节），
                    // 此时按双值顺序读、只取哨兵对应项；
                    // 8 字节时才是单哨兵值。
                    if fieldEnd - cursor >= 16 {
                        let zip64Uncompressed = try readZip64Field()
                        let zip64Compressed = try readZip64Field()
                        if localUncompressed == 0xFFFF_FFFF {
                            localUncompressed = zip64Uncompressed
                        }
                        if localCompressed == 0xFFFF_FFFF {
                            localCompressed = zip64Compressed
                        }
                    } else {
                        if localUncompressed == 0xFFFF_FFFF {
                            localUncompressed = try readZip64Field()
                        }
                        if localCompressed == 0xFFFF_FFFF {
                            localCompressed = try readZip64Field()
                        }
                    }
                    found = true
                    break
                }
                extraOffset += 4 + size
            }
            guard found else {
                throw ZipExtractorError.corruptedArchive(
                    "本地头 ZIP64 条目缺少扩展字段：\(entry.path)")
            }
        }
        // data descriptor（bit3）时本地尺寸可为 0（数据后才写）；
        // 非 0 的本地尺寸必须与中央目录相等，0 只在 bit3 时放行。
        let usesDataDescriptor = (localFlags | entry.flags) & 0x8 != 0
        if localCompressed != 0 || !usesDataDescriptor {
            guard localCompressed == entry.compressedSize else {
                throw ZipExtractorError.corruptedArchive(
                    "本地头压缩尺寸与中央目录不符：\(entry.path)"
                    + "（本地 \(localCompressed)/中央 \(entry.compressedSize)）")
            }
        }
        if localUncompressed != 0 || !usesDataDescriptor {
            guard localUncompressed == entry.uncompressedSize else {
                throw ZipExtractorError.corruptedArchive(
                    "本地头解压尺寸与中央目录不符：\(entry.path)"
                    + "（本地 \(localUncompressed)/中央 \(entry.uncompressedSize)）")
            }
        }
        let dataStart = entry.localHeaderOffset + headerBytes
        guard entry.compressedSize <= fileSize - dataStart else {
            throw ZipExtractorError.corruptedArchive(
                "条目数据不完整（文件可能未下载完）：\(entry.path)")
        }
        return dataStart
    }

    // MARK: - 单条目流式解压

    private static func extractEntry(
        _ entry: Entry,
        handle: FileHandle,
        fileSize: UInt64,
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

        // 本地文件头之后才是数据；本地头与中央目录一致性
        // （方法/文件名/尺寸/CRC）先校验再读数据区。
        let dataStart = try verifyLocalHeader(
            entry, handle: handle, fileSize: fileSize)
        try handle.seek(toOffset: dataStart)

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
                    guard UInt64(chunk.count) <= remaining,
                          written + UInt64(chunk.count) <= entry.uncompressedSize else {
                        throw ZipExtractorError.corruptedArchive(
                            "条目大小与中央目录不符：\(entry.path)")
                    }
                    try output.write(contentsOf: chunk)
                    remaining -= UInt64(chunk.count)
                    written += UInt64(chunk.count)
                    onProgress(entry.compressedSize - remaining)
                }
            }
        case 8: // deflate：Compression 流式解码
            written = try inflateStream(
                handle: handle, method: entry.method,
                compressedSize: entry.compressedSize,
                uncompressedSize: entry.uncompressedSize,
                output: output, path: entry.path, onProgress: onProgress)
        default:
            throw ZipExtractorError.unsupportedFeature(
                "压缩方法 \(entry.method)（\(entry.path)）")
        }
        guard written == entry.uncompressedSize else {
            throw ZipExtractorError.inflateFailed(
                "path=\(entry.path) method=\(entry.method) "
                + "compressedSize=\(entry.compressedSize) "
                + "uncompressedSize=\(entry.uncompressedSize) "
                + "written=\(written)，解压字节数与中央目录不符")
        }
    }

    /// raw deflate 流式解压（COMPRESSION_ZLIB 实际处理 raw deflate）。
    ///
    /// 0.1.10 重写（真机 .ips：EXC_BAD_ACCESS/SIGSEGV，
    /// _platform_memmove <- inflateStream）：旧实现用 Swift Array
    /// 作 src/dst 缓冲区，每轮在 withUnsafeMutableBufferPointer
    /// 闭包内把 stream.src_ptr 指向数组存储，闭包退出后又凭
    /// stream.src_ptr/src_size 重建未消费输入 Array——指针寿命
    /// 跨出闭包、数组 COW/重分配都可能让 memmove 读到已释放
    /// 存储。现改固定分配的裸缓冲区，整个解压期间地址不变：
    /// 未消费输入在同一缓冲区内 memmove 前移（长度经边界校验），
    /// 每轮 process 前重设 src/dst 指针与大小，produced/consumed
    /// 全部校验不越界；written 不得超过中央目录 uncompressedSize。
    /// 尺寸全程 UInt64/Int（64 位），512 KiB 分块，不存在
    /// >2 GB 条目在 Int32/UInt32 上的溢出。
    private static func inflateStream(
        handle: FileHandle,
        method: UInt16,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        output: FileHandle,
        path: String,
        onProgress: (UInt64) -> Void
    ) throws -> UInt64 {
        // 失败日志字段（0.1.11 遗留项）：每次抛错都带
        // path/method/压缩与解压尺寸/inLen（本轮喂入）/
        // consumed/produced（累计，本轮值附后）/written，
        // 经 errorDescription 进 DiagnosticLog 与界面提示。
        var totalConsumed: UInt64 = 0
        var totalProduced: UInt64 = 0
        var written: UInt64 = 0
        var lastInLen = 0
        var lastConsumed = 0
        var lastProduced = 0
        func failure(_ reason: String) -> ZipExtractorError {
            .inflateFailed(
                "path=\(path) method=\(method) "
                + "compressedSize=\(compressedSize) "
                + "uncompressedSize=\(uncompressedSize) "
                + "inLen=\(lastInLen) "
                + "consumed=\(totalConsumed)（本轮 \(lastConsumed)）"
                + "produced=\(totalProduced)（本轮 \(lastProduced)）"
                + "written=\(written)，\(reason)")
        }
        let capacity = chunkSize
        let srcBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer {
            srcBuffer.deallocate()
            dstBuffer.deallocate()
        }
        var stream = compression_stream(
            dst_ptr: dstBuffer, dst_size: 0,
            src_ptr: UnsafePointer(srcBuffer), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            == COMPRESSION_STATUS_OK else {
            throw failure("compression_stream_init 失败")
        }
        defer { compression_stream_destroy(&stream) }

        var remaining = compressedSize // 尚未读入缓冲区的压缩字节
        var srcCount = 0 // srcBuffer[0..<srcCount] 为未消费输入
        var finished = false
        while !finished {
            // 补满输入缓冲区（未消费部分已前移到缓冲区头部）。
            if srcCount < capacity, remaining > 0 {
                try autoreleasepool {
                    let want = Int(min(UInt64(capacity - srcCount), remaining))
                    guard let chunk = try handle.read(upToCount: want),
                          !chunk.isEmpty, chunk.count <= want else {
                        throw failure("条目数据不完整（读取压缩数据失败）")
                    }
                    chunk.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            memcpy(srcBuffer + srcCount, base, chunk.count)
                        }
                    }
                    srcCount += chunk.count
                    remaining -= UInt64(chunk.count)
                }
            }
            // remaining == 0 表示全部压缩字节已读入（或已消费），
            // 本轮及后续排空轮次都带 FINALIZE。
            let flags: Int32 = remaining == 0
                ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            lastInLen = srcCount
            stream.src_ptr = UnsafePointer(srcBuffer)
            stream.src_size = srcCount
            stream.dst_ptr = dstBuffer
            stream.dst_size = capacity
            let status = compression_stream_process(&stream, flags)
            // 边界校验：框架回报的剩余量不得超过喂入量。
            guard stream.dst_size >= 0, stream.dst_size <= capacity,
                  stream.src_size >= 0, stream.src_size <= srcCount else {
                throw failure(
                    "框架回报越界 src_size=\(stream.src_size) "
                    + "dst_size=\(stream.dst_size) status=\(status)")
            }
            let produced = capacity - stream.dst_size
            let consumed = srcCount - stream.src_size
            lastConsumed = consumed
            lastProduced = produced
            totalConsumed += UInt64(consumed)
            totalProduced += UInt64(produced)
            if produced > 0 {
                guard written + UInt64(produced) <= uncompressedSize else {
                    throw ZipExtractorError.corruptedArchive(
                        "解压输出超过中央目录声明大小：path=\(path) "
                        + "method=\(method) compressedSize=\(compressedSize) "
                        + "uncompressedSize=\(uncompressedSize) "
                        + "inLen=\(lastInLen) consumed=\(totalConsumed)"
                        + "（本轮 \(lastConsumed)）produced=\(totalProduced)"
                        + "（本轮 \(lastProduced)）written=\(written)")
                }
                try autoreleasepool {
                    try output.write(
                        contentsOf: Data(bytes: dstBuffer, count: produced))
                }
                written += UInt64(produced)
            }
            // 未消费输入在同一固定缓冲区内前移，长度已校验。
            if stream.src_size > 0, consumed > 0 {
                memmove(srcBuffer, srcBuffer + consumed, stream.src_size)
            }
            srcCount = stream.src_size
            onProgress(compressedSize - remaining - UInt64(srcCount))
            switch status {
            case COMPRESSION_STATUS_OK:
                if produced == 0, consumed == 0 {
                    // 无进展：还有输入可补则下一轮补满再试；
                    // 输入已尽或缓冲区满仍无进展即判定失败，防死循环。
                    if remaining == 0 || srcCount == capacity {
                        throw failure(
                            "inflate 无进展（remaining=\(remaining) "
                            + "srcCount=\(srcCount) status=\(status)）")
                    }
                }
            case COMPRESSION_STATUS_END:
                guard remaining == 0 else {
                    throw ZipExtractorError.corruptedArchive(
                        "deflate 流提前结束，仍有 \(remaining) 字节未读："
                        + "path=\(path) method=\(method) "
                        + "compressedSize=\(compressedSize) "
                        + "uncompressedSize=\(uncompressedSize) "
                        + "inLen=\(lastInLen) consumed=\(totalConsumed)"
                        + "（本轮 \(lastConsumed)）produced=\(totalProduced)"
                        + "（本轮 \(lastProduced)）written=\(written)")
                }
                finished = true
            default:
                throw failure("compression_stream_process 失败 status=\(status)")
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
