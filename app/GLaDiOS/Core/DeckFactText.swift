// SPDX-License-Identifier: GPL-3.0-only
// Keep BCDGameFact labels stable for navigation and external product links.
// Only format the value when the corresponding row defines its meaning.
enum DeckFactText {
    static func title(_ key: String) -> String {
        switch key {
        case "Last played": "上次游玩"
        case "Play time": "游玩时长"
        case "Size": "占用空间"
        case "Installed on": "安装位置"
        case "Store": "来源"
        case "Program": "程序"
        case "Settings": "配置"
        case "Download", "Download size": "下载大小"
        case "Size on this device": "安装后占用"
        case "Needs": "所需空间"
        default: key
        }
    }

    static func value(_ text: String, for key: String) -> String {
        switch key {
        case "Program":
            for bits in ["32", "64"] {
                let name = bits + "-bit"
                if text == name || text.hasPrefix(name + " · ") {
                    return bits + " 位" + text.dropFirst(name.count)
                }
            }
        case "Download size", "Size on this device":
            if text.hasPrefix("About "), text.dropFirst(6).first?.isNumber == true {
                return "约 " + text.dropFirst(6)
            }
        case "Last played" where text == "Not yet": return "尚未游玩"
        case "Installed on" where text == "This device": return "本机存储"
        case "Installed on" where text == "External drive": return "外置存储"
        case "Store" where text == "Added by you": return "本地添加"
        case "Settings":
            switch text {
            case "Standard": return "标准"
            case "Auto-tuned": return "自动调整"
            case "Auto-tune on": return "已开启自动调优"
            case "Recommended": return "推荐配置"
            case "Your own": return "自定义"
            default: break
            }
        default: break
        }
        return text
    }
}
