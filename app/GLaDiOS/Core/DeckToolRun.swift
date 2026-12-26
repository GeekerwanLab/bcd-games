// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A tool is never a replacement launch profile. Only a user-confirmed request
/// reaches the Wine launcher. The request has no URL scheme or persistence.
struct DeckToolRun: Sendable, Identifiable {
    enum Directory: String, CaseIterable, Sendable {
        case program = "程序所在目录"
        case game = "游戏安装目录"
    }
    enum Graphics: String, CaseIterable, Sendable {
        case inherit = "自动（优先游戏设置）"
        case off = "关闭"
        case zink = "桌面 OpenGL（Zink）"
        case gles = "OpenGL ES"

        /// Never replay an arbitrary game config or the game's launch command.
        func config(inheriting value: String?) -> String? {
            let choice: String?
            switch self {
            case .inherit: choice = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            case .off: choice = "off"
            case .zink: choice = "zink"
            case .gles: choice = "gles"
            }
            guard let choice, ["off", "zink", "gles"].contains(choice) else { return nil }
            return "gl-backend = " + choice
        }

        /// A 64-bit .NET 7+ process may reserve a 256 GiB GC range even
        /// before showing its first window. Use only the tool session's
        /// config and respect an explicit GC setting. Values are hex bytes.
        func settings(game: [String: String]) -> String? {
            var lines: [String] = []
            if let gl = config(inheriting: game["gl-backend"] ?? game["env.MADEIRA_GL_BACKEND"]) {
                lines.append(gl)
            }
            let key = "env." + DeckWindowsPolicy.gc
            if let value = game[key], !value.isEmpty {
                let digits = value.lowercased().hasPrefix("0x") ? String(value.dropFirst(2)) : value
                if (1...16).contains(digits.utf8.count), digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                   let limit = UInt64(digits, radix: 16), limit > 0 {
                    lines.append(key + " = " + digits)
                }
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    let id = UUID()
    let gameID: String
    let root: DeckFileRoot
    let program: DeckFileItem
    let bits: Int
    let directory: Directory
    let graphics: Graphics
    let arguments: String
    var exe: String { root.windowsPath(program.path) }
    var cwd: String { root.windowsPath(directory == .program ? program.path.parent : .root) }

    init(gameID: String, root: DeckFileRoot, program: DeckFileItem,
         directory: Directory = .program, arguments: String = "", graphics: Graphics = .inherit) throws {
        self.gameID = gameID
        self.root = root
        self.program = program
        self.directory = directory
        self.graphics = graphics
        self.arguments = arguments
        bits = try Self.check(root, program)
        guard !arguments.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" }),
              arguments.utf16.count <= 4096, exe.utf16.count < 1024, cwd.utf8.count < 500 else {
            throw DeckFileError.message("路径或参数过长，或含有换行等控制字符。请缩短后重试。")
        }
    }

    func revalidate() throws {
        guard try Self.check(root, program) == bits else { throw DeckFileError.changed }
    }

    /// PE file header and optional-header magic. Reject renamed archives,
    /// DLLs, native ARM programs and truncated image tables before requesting JIT.
    static func check(_ root: DeckFileRoot, _ item: DeckFileItem) throws -> Int {
        guard item.ext == "exe", item.stamp.size >= 128 else { throw DeckFileError.format }
        let input = try root.read(item)
        defer { try? input.close() }
        func read(_ position: UInt64, _ count: Int) throws -> Data {
            try input.seek(toOffset: position)
            guard let data = try input.read(upToCount: count), data.count == count else { throw DeckFileError.format }
            return data
        }
        func word(_ data: Data, _ i: Int) -> Int { Int(data[i]) | (Int(data[i+1]) << 8) }
        let dos = try read(0, 64)
        let offset = word(dos, 60) | (word(dos, 62) << 16)
        guard word(dos, 0) == 0x5a4d, offset >= 64, offset <= item.stamp.size - 26 else { throw DeckFileError.format }
        let pe = try read(UInt64(offset), 26)
        let flags = word(pe, 22), count = word(pe, 6), length = word(pe, 20)
        guard pe.prefix(4) == Data([80, 69, 0, 0]), flags & 0x2002 == 2, (1...96).contains(count),
              offset + 24 + length + count * 40 <= item.stamp.size else { throw DeckFileError.format }
        switch (word(pe, 4), word(pe, 24)) {
        case (0x014c, 0x10b) where length >= 96: return 32
        case (0x8664, 0x20b) where length >= 112: return 64
        default: throw DeckFileError.format
        }
    }

    /// Passed to CreateProcessW as three independent UTF-16 strings, never
    /// interpolated into a batch file, the shell, a library record or a log.
    var payload: Data {
        var data = Data("IDT1".utf8)
        for value in [exe, cwd, arguments] {
            for unit in value.utf16 {
                data.append(UInt8(truncatingIfNeeded: unit))
                data.append(UInt8(unit >> 8))
            }
            data.append(contentsOf: [0, 0])
        }
        return data
    }
}

struct DeckToolResult: Equatable, Sendable {
    enum State: UInt32, Sendable { case running = 1, children = 2, exited = 3, failed = 4, untracked = 5 }
    let state: State
    let code: UInt32

    init?(_ data: Data) {
        guard data.count == 12 && data.prefix(4) == Data("IDT1".utf8) else { return nil }
        func value(_ index: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)) }
        }
        guard let state = State(rawValue: value(4)) else { return nil }
        self.state = state
        code = value(8)
    }

    var finished: Bool { [.exited, .failed, .untracked].contains(state) }

    var message: String {
        let number = code > 65535 ? String(format: "0x%08X", code) : String(code)
        switch state {
        case .running: return "临时程序正在运行"
        case .children: return "主程序已退出（\(number)），仍在等待子进程。"
        case .failed:
            let reason: String
            switch code {
            case 2, 3, 267: reason = "找不到程序或工作目录。请检查文件和外置存储。"
            case 5: reason = "无法访问程序或安装目录。请检查写入权限。"
            case 126, 127: reason = "缺少运行所需的模块。请确认已完整解压安装包。"
            case 193, 216: reason = "程序格式或处理器架构不兼容。"
            case 740: reason = "此工具要求提升 Windows 权限，当前环境无法提供。"
            case 1359: reason = "Wine 无法创建进程。若在启动 32 位程序，请检查「安装自检」中的内存权限和可用地址空间。"
            default: reason = "请检查程序依赖和工作目录。"
            }
            return "临时程序启动失败（\(number)）。" + reason
        case .exited, .untracked:
            let suffix: String
            switch code {
            case 0: suffix = "请核对安装器的结果。"
            case 1602: suffix = "安装已取消。"
            case 1359: suffix = "程序报告内部错误。若安装器无法启动 32 位组件，可能缺少连续的虚拟地址空间。可尝试原生解压或应用差分补丁。"
            case 1641, 3010: suffix = "安装器请求重启，请退出并重新打开 GLaDiOS。"
            case 0xc0000135, 0xc000007b: suffix = "请检查运行库、程序位数和安装包是否完整。"
            default: suffix = "请核对安装器要求和运行库。"
            }
            return "主程序退出码 \(number)。" + suffix + (state == .untracked ? "未能跟踪全部子进程。" : "")
        }
    }
}
