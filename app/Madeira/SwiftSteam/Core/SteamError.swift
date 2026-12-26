// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 Jfishin, 125hz
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Portions copyright 2026 intraducine and ft7t8drgwf-wq: code taken from https://github.com/willfaust/Madeira (pull requests #477, #490 and #493)
// under GPL-3.0-or-later and modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.
//
// Derived from Jfishin's Madeira Steam client, used in Madeira with the
// author's permission (see docs/STEAM_SIGNIN.md, "Provenance"). The sign-in
// errors are the ones sign-in raises; the connection, library and download
// errors belong to the owned library and downloads (docs/STEAM_LIBRARY.md).
// Modified by BCD (thebcd69), 2026-11-05: `betaCodeNeeded` (version selection).
// Transport error policy adapted from kuscholar/iDeck; see docs/STEAM_LIBRARY.md.

import Foundation

/// Errors raised by the Steam sign-in, library and download code.
enum SteamError: LocalizedError, Equatable {
    /// Logon EResults that mean the stored sign-in token itself is unusable:
    /// InvalidPassword, AccessDenied, AccountNotFound, Revoked, Expired,
    /// InvalidSignature.
    static let signInExpiredCodes: Set<UInt32> = [5, 15, 18, 26, 27, 94]

    // Sign-in
    case authenticationFailed(String)
    case invalidCredentials
    case rateLimited
    case accountDisabled
    case rsaKeyFetchFailed
    case qrCodeExpired
    case authSessionExpired
    case protobufError(String)

    // Connection
    case noServersAvailable
    case connectionFailed(String)
    /// Safe transport identity only; no URL, headers or credential-bearing error payload.
    case transportFailed(domain: String, code: Int)
    case connectionTimeout
    case disconnected
    /// The CM refused the logon with this EResult. Lets callers tell a revoked
    /// or expired sign-in from a transient network failure.
    case logonDenied(UInt32)
    case invalidMessage

    // Library
    case appInfoNotFound(UInt32)
    case depotNotFound(UInt32)

    // Content
    case manifestFetchFailed(String)
    case chunkDownloadFailed(String)
    /// A content server answered with this HTTP status.
    case contentHTTP(Int)
    /// Every content server refused a depot's file list (HTTP 401 or 403), also with fresh authorization and a fresh request code.
    case contentRefused(Int)
    case decryptionFailed(String)
    case decompressionFailed
    /// A downloaded chunk could not be decoded; the value names the encoding
    /// (vzip, vzstd, zip) or its leading bytes.
    case chunkDecodeFailed(String)
    case checksumMismatch
    case depotKeyNotFound(UInt32)
    case insufficientDiskSpace(needed: UInt64, available: UInt64)
    /// The chosen branch is password-protected and Steam did not accept the
    /// kept beta code for it (or none is kept).
    case betaCodeNeeded(String)

    var errorDescription: String? {
        switch self {
        case .authenticationFailed(let reason):
            return reason
        case .invalidCredentials:
            return "Steam 账号名或密码不正确。"
        case .rateLimited:
            return "Steam 暂时限制了登录次数，请稍后重试。"
        case .accountDisabled:
            return "Steam 已停用此账号。"
        case .rsaKeyFetchFailed:
            return "未能获取 Steam 用于保护密码的密钥，请重试。"
        case .qrCodeExpired:
            return "二维码已过期，请刷新后重新扫描。"
        case .authSessionExpired:
            return "登录超时，请重新登录。"
        case .protobufError(let detail):
            return "无法读取 Steam 的回复（\(detail)）。"
        case .noServersAvailable:
            return "未找到可连接的 Steam 服务器。"
        case .connectionFailed(let reason):
            return "无法连接 Steam。\(reason)"
        case .transportFailed(let domain, let code):
            if domain == NSURLErrorDomain {
                switch URLError.Code(rawValue: code) {
                case .secureConnectionFailed:
                    return "无法与 Steam 建立安全连接（\(code)）。请检查网络或 VPN 后重试。"
                case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                    return "无法验证 Steam 服务器证书（\(code)）。请检查设备日期和网络设置。"
                case .clientCertificateRejected, .clientCertificateRequired:
                    return "Steam 要求提供客户端证书或拒绝了该证书（\(code)）。请检查网络或 VPN 设置。"
                default: break
                }
            }
            return "无法连接 Steam（\(domain)，\(code)）。请检查网络后重试。"
        case .connectionTimeout:
            return "Steam 响应超时。请检查网络后重试。若网络正常但仍超时，"
                + "请重新登录 Steam。"
        case .disconnected:
            return "与 Steam 的连接已断开。"
        case .logonDenied(let code):
            return SteamError.signInExpiredCodes.contains(code)
                ? "Steam 登录已失效，请重新登录。"
                : "Steam 拒绝了连接（错误码 \(code)），请稍后重试。"
        case .invalidMessage:
            return "无法识别 Steam 返回的消息。"
        case .appInfoNotFound(let appID):
            return "Steam 未返回应用 \(appID) 的详情。"
        case .depotNotFound:
            return "Steam 没有提供这款游戏的 Windows 版下载。"
        case .manifestFetchFailed(let reason):
            return "无法加载游戏文件列表。\(reason)"
        case .chunkDownloadFailed(let reason):
            return "下载已停止。\(reason)"
        case .contentHTTP(let status):
            return "下载已停止。内容服务器返回 HTTP \(status)。"
        case .contentRefused(let status):
            return "已重新请求下载许可，Steam 服务器仍未提供游戏文件列表（HTTP \(status)）。"
                + "请等待几分钟后点「重试」，已下载的内容会保留。若仍然失败，"
                + "请检查游戏是否仍在 Steam 库中，并查看日志。"
        case .decryptionFailed(let reason):
            return "无法解密游戏数据。\(reason)"
        case .decompressionFailed:
            return "无法解压已下载的数据。"
        case .chunkDecodeFailed(let format):
            return "无法解析游戏数据块（\(format)）。请重试，已下载的内容会保留。"
        case .checksumMismatch:
            return "下载的数据块未通过校验。"
        case .depotKeyNotFound:
            return "Steam 未授权此账号下载游戏文件，请确认此账号拥有该游戏。"
        case .insufficientDiskSpace(let needed, let available):
            return String(format: "下载需要 %.1f GB，设备仅剩 %.1f GB 可用。",
                          Double(needed) / 1_000_000_000, Double(available) / 1_000_000_000)
        case .betaCodeNeeded(let branch):
            return "版本 \(branch) 需要 Steam 测试码。请在游戏的「选项 → 版本」中输入有效测试码，或选择其他版本。"
        }
    }
}

/// Where a Steam Guard code comes from.
enum SteamGuardType: String, Codable {
    case email = "email"
    case device = "device"          // Steam Mobile Authenticator
}

/// An endpoint/route negotiation failure can be isolated by trying another CM.
/// Explicit trust failures and cancellation must not be hidden by retries.
enum SteamCMTransportPolicy {
    static func canTryAnotherServer(_ error: Error) -> Bool {
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: failure.code) {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .secureConnectionFailed: return true
        default: return false
        }
    }
    static func sanitized(_ error: Error) -> SteamError {
        let failure = error as NSError
        let domain = [NSURLErrorDomain, NSPOSIXErrorDomain].contains(failure.domain) ? failure.domain : "other"
        return .transportFailed(domain: domain, code: failure.code)
    }
}
