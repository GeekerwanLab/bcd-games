// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Policy and user-facing copy for selecting the Metal graphics backend.
/// Optimized Metal 3 is the default; Metal 4 remains strictly opt-in for development and testing.
enum DeckMetalBackend {
    static let key = "mtl4-backend"
    static let envKey = "env.MADEIRA_MTL4"
    static let enabledValue = "auto"
    static let title = "Metal 4 图形后端（实验性）"
    static let warning = "默认使用已优化的 Metal 3 后端。警告：Metal 4 后端目前仍处于初级阶段，可能出现偶发卡顿、画面异常或兼容性问题，仅供开发与测试使用，普通游玩请保持关闭。修改后需重新启动游戏生效。"
    static let confirmTitle = "启用实验性 Metal 4 后端？"
    static let confirmMessage = "Metal 4 后端目前仍处于初级阶段，仅供开发与测试使用，可能出现偶发卡顿或兼容性问题。普通游玩请保持关闭，继续使用已优化的 Metal 3 默认后端。"
    static let confirmAction = "仍要启用（仅供开发）"

    static func isExperimentalEnabled(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "on", "true", "yes", "auto":
            return true
        default:
            return false
        }
    }

    static func configValue(forExperimentalEnabled on: Bool) -> String? {
        on ? enabledValue : nil
    }

    static func requiresConfirmation(key candidate: String, value: String?) -> Bool {
        let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized == key || normalized == envKey.lowercased() else { return false }
        return isExperimentalEnabled(value)
    }

    static func effectiveEnabled(values: [String: String]) -> Bool {
        if let env = values[envKey], !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isExperimentalEnabled(env)
        }
        return isExperimentalEnabled(values[key])
    }

    static func effectiveSummary(values: [String: String]) -> String {
        if let env = values[envKey], !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let backend = isExperimentalEnabled(env) ? "Metal 4（实验性）" : "已优化的 Metal 3"
            return "当前配置：\(backend)（由 \(envKey) 覆盖）"
        }
        if let cfg = values[key], !cfg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let backend = isExperimentalEnabled(cfg) ? "Metal 4（实验性）" : "已优化的 Metal 3"
            return "当前配置：\(backend)（由 \(key) 覆盖）"
        }
        return "当前配置：已优化的 Metal 3（默认）"
    }
}
