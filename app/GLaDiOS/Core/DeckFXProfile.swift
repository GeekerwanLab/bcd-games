// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A draft only ever sees the five local controls. Commit them in one replace
/// so the engine never observes a mode and two factors from different edits.
struct DeckFXDraft: Equatable, Sendable {
    typealias FX = BCDLocalFX
    var mode: String
    var source: String
    var input: String
    var temporal: String
    var spatial: String

    init(_ values: [String:String] = [:]) {
        let saved = values[FX.key] ?? ""
        mode = saved == "off" ? "" : saved
        source = values[FX.source] ?? "ngx"
        input = values[FX.input] ?? ""
        temporal = values[FX.temporal] ?? ""
        spatial = values[FX.spatial] ?? ""
    }
    var enabled: Bool { !mode.isEmpty }
    var automatic: Bool { mode == "auto" }
    var custom: Bool { mode == "custom" }
    var ngx: Bool { source == "ngx" }
    var xess: Bool { source == "xess" }
    var bridged: Bool { ngx || xess }
    var sourceTitle: String { xess ? "XeSS" : (ngx ? "DLSS" : "游戏时域") }
    var friendly: String {
        if !enabled { return "关闭" }
        if automatic { return "自动" }
        return FX.presets.first { $0.0 == mode }?.1 ?? (custom ? "自定义" : "请重新选择")
    }
    var fields: [String:String] {
        func numeric(_ s: String) -> String {
            FX.clean(s).replacingOccurrences(of:"×",with:"x").replacingOccurrences(of:"X",with:"x")
                .replacingOccurrences(of:",",with:".").replacingOccurrences(of:"，",with:".")
        }
        return [FX.key:mode, FX.source:source, FX.input:numeric(input), FX.temporal:numeric(temporal),
                FX.spatial:numeric(spatial)]
    }
    /// Remember the last manual values when choosing a preset. Only a valid
    /// manual draft may write them. No driver options or env.* are managed here.
    var changes: [String:String] {
        guard enabled else { return [FX.key:"off"] }
        // Remove the last manual pin. The preferred API can change when a
        // title is updated, and dual is session-only, never a saved source.
        if automatic { return [FX.key:"auto", FX.source:""] }
        if custom { return fields }
        return [FX.key:mode, FX.source:source]
    }
    func plan(resolution: String, screen: FX.Size) -> Result<FX.Plan?,FX.Issue> {
        if automatic && !bridged { return .failure(.mode) }
        if enabled && !bridged && source != "native" { return .failure(.mode) }
        return FX.plan(fields,resolution:resolution,screen:screen)
    }
    mutating func customize() {
        // Use the preset's exact factors, leaving input automatic. Recomputing
        // them from a rounded even width can invalidate the other dimension.
        if let preset = FX.presets.first(where: { $0.0 == mode }) {
            input = ""
            temporal = FX.factor(preset.2)
            spatial = FX.factor(preset.3)
        }
        mode = "custom"
    }
}

enum DeckFXWriteError: Error, Equatable {
    case malformed, changed, unavailable, unsupported, invalid
    var message: String {
        switch self {
        case .malformed: "配置文件格式异常。请先检查游戏的配置文件。"
        case .changed: "另一个页面已经修改了超分设置。请重新打开本页确认。"
        case .unavailable: "无法读写当前游戏的设置，请检查可用存储空间。"
        case .unsupported: "此设备或当前程序不支持所选的超分方式。"
        case .invalid: "请检查渲染分辨率和两段倍率。"
        }
    }
}

enum DeckFXFile {
    typealias FX = BCDLocalFX
    private static func lines(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences:false) { $0 == "\n" || $0 == "\r\n" }
    }
    private static func pair(_ row: Substring) -> (String,String)? {
        guard let pos = row.firstIndex(of:"=") else { return nil }
        let name = row[..<pos].trimmingCharacters(in:.whitespaces)
        guard FX.settings.contains(name) else { return nil }
        return (name,row[row.index(after:pos)...].trimmingCharacters(in:.whitespaces))
    }
    static func values(_ text: String) -> [String:String] {
        var found: [String:String] = [:]
        for line in lines(text) {
            if let (k,v) = pair(line) { found[k] = v }
        }
        return found
    }
    static func merged(_ text: String, expected: [String:String], draft: DeckFXDraft,
                       resolution: String, screen: FX.Size) throws -> String {
        guard values(text) == expected else { throw DeckFXWriteError.changed }
        guard case .success = draft.plan(resolution:resolution,screen:screen) else { throw DeckFXWriteError.invalid }
        let edits = draft.changes
        for (key,value) in edits {
            guard FX.settings.contains(key), value.utf8.count <= 24,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 46 }) else {
                throw DeckFXWriteError.invalid
            }
        }
        let joiner = text.contains("\r\n") ? "\r\n" : "\n"
        var kept = lines(text).filter { row in
            guard let (key,_) = pair(row) else { return true }
            return edits[key] == nil
        }.map(String.init)
        if kept.last == "" { kept.removeLast() }
        for key in edits.keys.sorted() {
            if let value=edits[key], !value.isEmpty { kept.append(key+" = "+value) }
        }
        return kept.isEmpty ? "" : kept.joined(separator:joiner)+joiner
    }
    static func load(_ url: URL) throws -> String {
        do {
            let data = try Data(contentsOf:url)
            guard data.count <= 4*1024*1024, let text=String(data:data,encoding:.utf8),
                  !text.utf8.contains(0) else { throw DeckFXWriteError.malformed }
            return text
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ""
        } catch let error as DeckFXWriteError { throw error }
        catch { throw DeckFXWriteError.unavailable }
    }
    @discardableResult
    static func write(_ url: URL, expected: [String:String], draft: DeckFXDraft,
                      resolution: String, screen: FX.Size) throws -> [String:String] {
        let before = try load(url)
        let after = try merged(before,expected:expected,draft:draft,resolution:resolution,screen:screen)
        guard after != before else { return expected }
        do { try Data(after.utf8).write(to:url,options:.atomic) }
        catch { throw DeckFXWriteError.unavailable }
        return values(after)
    }
}
