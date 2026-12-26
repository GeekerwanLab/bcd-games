// SPDX-License-Identifier: GPL-3.0-only
import UserNotifications

/// The system draws the leading icon. A new, user-requested local notification
/// lets the owner compare it to DeckMark without a game, download or account.
enum DeckNotificationCheck {
    static let identifier = "gladios.notification.icon-check"

    static func schedule() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return "尚未申请通知权限。下载游戏时可按提示允许通知。"
        case .denied:
            return "通知权限已关闭。可在系统「设置 › 通知 › GLaDiOS」中开启。"
        case .authorized, .provisional, .ephemeral:
            break
        @unknown default:
            return "无法确认通知权限，未发送测试通知。"
        }
        let instructions: String
        if settings.alertSetting == .enabled {
            instructions = "已安排测试。请在 5 秒内返回主屏幕，查看新通知。"
        } else if settings.notificationCenterSetting == .enabled {
            instructions = "已安排测试。请返回主屏幕，5 秒后在通知中心查看。"
        } else if settings.lockScreenSetting == .enabled {
            instructions = "已安排测试。请在 5 秒内锁屏，查看新通知。"
        } else {
            return "没有可见的通知样式。可在系统设置中开启横幅、锁定屏幕或通知中心。"
        }
        let content = UNMutableNotificationContent()
        content.title = "GLaDiOS 通知图标测试"
        content.body = "请核对左侧的橙眼图标。此测试未启动下载。"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        do {
            // A second tap replaces only our pending check, leaving downloads,
            // pairing and background session notifications alone.
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            return instructions
        } catch {
            return "未能安排测试通知，请稍后再试。"
        }
    }
}
