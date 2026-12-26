// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 Jfishin, 125hz
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Portions copyright 2026 intraducine: code taken from https://github.com/willfaust/Madeira (pull request #477)
// under GPL-3.0-or-later and modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.
//
// Derived from Jfishin's Madeira Steam client, used in Madeira with the
// author's permission (see docs/STEAM_SIGNIN.md, "Provenance"). Adapted for
// the owned library and downloads (docs/STEAM_LIBRARY.md).
// Endpoint exclusion adapted from kuscholar/iDeck; see docs/STEAM_LIBRARY.md.

import Foundation

/// Discovers and manages Steam CM (Connection Manager) WebSocket endpoints.
actor CMServerList {
    /// A CM server endpoint (WebSocket)
    struct CMServer: Codable, Sendable {
        let host: String
        let port: UInt16
        var lastAttempt: Date?
        var failCount: Int = 0

        var isHealthy: Bool { failCount < 3 }

        var endpoint: String { "\(host):\(port)" }

        var url: URL { URL(string: "wss://\(host):\(port)/cmsocket/")! }
    }

    private var servers: [CMServer] = []
    private var lastFetched: Date?
    private let cacheKey = "swiftsteam_cm_servers_websocket"
    private let staleInterval: TimeInterval = 3600

    // A short, timestamped directory cache belongs to this installation. Never
    // persist an account, an IP override, or a token. A failed lookup never
    // extends the life of the cached list.
    private let defaults: UserDefaults
    private let directory: URLSession
    // Last-resort WSS discovery endpoint used by SteamKit's SmartCMServerList.
    // This is never used for downloads. TLS and Steam logon still run normally.
    private let bootstrap = CMServer(host: "cmp1-sea1.steamserver.net", port: 443)
    private var usingCache = false
    private var retryAfter = Date.distantPast
    private var stampKey: String { cacheKey + ".date" }
    private var goodKey: String { cacheKey + ".recent" }
    init(defaults: UserDefaults = .standard, directory: URLSession = .shared) {
        self.defaults = defaults
        self.directory = directory
    }

    private static func valid(_ server: CMServer) -> Bool {
        let host = server.host
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return server.port != 0 && host.utf8.count <= 253 && labels.count > 1 &&
            labels.allSatisfy { label in
                !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
            }
    }

    private var lastHealthy: CMServer? {
        guard let time = defaults.object(forKey: goodKey + ".time") as? Date,
              (0..<staleInterval).contains(Date().timeIntervalSince(time)),
              let data = defaults.data(forKey: goodKey + ".server"), data.count < 1024,
              let recent = try? JSONDecoder().decode(CMServer.self, from: data), Self.valid(recent),
              recent.host.hasSuffix(".steamserver.net") || recent.host.hasSuffix(".steampowered.com")
        else { return nil }
        return CMServer(host: recent.host, port: recent.port)
    }

    // MARK: - Public API

    /// Get the best available CM server to connect to
    func getServer(excluding: Set<String> = []) async throws -> CMServer {
        try Task.checkCancellation()
        if servers.isEmpty, let cached = loadCachedServers(),
           let fetched = defaults.object(forKey: stampKey) as? Date,
           (0..<staleInterval).contains(Date().timeIntervalSince(fetched)) {
            servers = cached
            lastFetched = fetched
            usingCache = true
            SteamLog.event("[steam-net] cm-directory=warm count=\(cached.count)")
        }
        if servers.isEmpty, let last = lastHealthy, !excluding.contains(last.endpoint) {
            // Only a recent successful WSS endpoint, never a refreshed timestamp
            // on the entire stale directory. Retry discovery if this route fails.
            servers = [last]
            lastFetched = defaults.object(forKey: goodKey + ".time") as? Date
            usingCache = true
            SteamLog.event("[steam-net] cm-directory=recent")
        }
        // Leave a chance for a new directory after two stale routes or a tiny
        // cache. Never select an endpoint already tried by this connection.
        let needFresh = usingCache && (excluding.count >= 2 || servers.allSatisfy { excluding.contains($0.endpoint) })
        if servers.isEmpty || ((isListStale || needFresh) && retryAfter <= Date()) {
            do { try await refreshServerList() }
            catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                let ns = error as NSError
                if ns.domain == NSURLErrorDomain {
                    switch ns.code {
                    case NSURLErrorCancelled, NSURLErrorUserAuthenticationRequired, NSURLErrorUserCancelledAuthentication,
                         NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
                         NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                         NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                         NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
                        throw error
                    default: break
                    }
                }
                if let cached = loadCachedServers(), cached.contains(where: { !excluding.contains($0.endpoint) }) {
                    servers = cached
                    SteamLog.event("[steam-net] cm-directory=stale count=\(cached.count)")
                } else {
                    guard !excluding.contains(bootstrap.endpoint) else { throw error }
                    servers = [bootstrap]
                    SteamLog.event("[steam-net] cm-directory=bootstrap")
                }
                usingCache = true
                retryAfter = Date().addingTimeInterval(60)
            }
        }
        try Task.checkCancellation()

        let available = servers.filter { !excluding.contains($0.endpoint) }
        guard !available.isEmpty else { throw SteamError.noServersAvailable }
        guard let server = available
            .filter({ $0.isHealthy })
            .sorted(by: { ($0.lastAttempt ?? .distantPast) < ($1.lastAttempt ?? .distantPast) })
            .first
        else {
            for i in servers.indices where !excluding.contains(servers[i].endpoint) {
                servers[i].failCount = 0
            }
            guard let server = servers.first(where: { !excluding.contains($0.endpoint) }) else {
                throw SteamError.noServersAvailable
            }
            return server
        }

        return server
    }

    func markFailed(endpoint: String) {
        if let index = servers.firstIndex(where: { $0.endpoint == endpoint }) {
            if defaults.string(forKey: goodKey) == endpoint {
                for key in [goodKey, goodKey + ".time", goodKey + ".server"] { defaults.removeObject(forKey: key) }
            }
            servers[index].failCount += 1
            servers[index].lastAttempt = Date()
        }
    }

    func markSuccess(endpoint: String) {
        if let index = servers.firstIndex(where: { $0.endpoint == endpoint }) {
            servers[index].failCount = 0
            servers[index].lastAttempt = Date()
            let item = servers[index]
            if Self.valid(item), (item.host.hasSuffix(".steamserver.net") || item.host.hasSuffix(".steampowered.com")),
               let bytes = try? JSONEncoder().encode(CMServer(host: item.host, port: item.port)) {
                defaults.set(endpoint, forKey: goodKey)
                defaults.set(bytes, forKey: goodKey + ".server")
                defaults.set(Date(), forKey: goodKey + ".time")
            }
        }
    }

    func refreshServerList() async throws {
        let freshServers = try await fetchServerList()
        guard !freshServers.isEmpty else {
            throw SteamError.noServersAvailable
        }
        try Task.checkCancellation()
        usingCache = false
        retryAfter = .distantPast
        servers = freshServers
        lastFetched = Date()
        cacheServerList()
    }

    // MARK: - Private

    private var isListStale: Bool {
        guard let lastFetched else { return true }
        return Date().timeIntervalSince(lastFetched) > staleInterval
    }

    /// Fetch WebSocket CM server list from Steam Web API
    private func fetchServerList() async throws -> [CMServer] {
        let urlString = "https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cellid=0&cmtype=websockets"
        guard let url = URL(string: urlString) else {
            throw SteamError.connectionFailed("its server list address is invalid.")
        }

        let began = ProcessInfo.processInfo.systemUptime
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        let (data, response) = try await directory.data(for: request)
        try Task.checkCancellation()
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.url?.host == url.host,
              httpResponse.url?.scheme == "https" else { throw URLError(.secureConnectionFailed) }
        if [401,403,407].contains(httpResponse.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard httpResponse.statusCode == 200, data.count <= (1 << 20) else {
            throw SteamError.connectionFailed("its server list didn't load.")
        }

        // Response format: { "response": { "serverlist": [ { "endpoint": "host:port", ... }, ... ] } }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let serverResponse = json["response"] as? [String: Any],
              let serverList = serverResponse["serverlist"] as? [[String: Any]] else {
            throw SteamError.connectionFailed("its server list came back unreadable.")
        }

        // Each entry has an "endpoint" field: "hostname:port"
        let servers = serverList.compactMap { entry -> CMServer? in
            guard let endpoint = entry["endpoint"] as? String else { return nil }
            let parts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let port = UInt16(parts[1]) else { return nil }
            return CMServer(host: String(parts[0]), port: port)
        }

        let elapsed = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
        SteamLog.event("[steam-net] cm-directory=web ms=\(elapsed) count=\(servers.count)")
        SteamLog.trace("Fetched \(servers.count) WebSocket CM servers")
        return Array(servers.filter(Self.valid).prefix(128))
    }

    // MARK: - Caching

    private func cacheServerList() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: cacheKey)
            defaults.set(lastFetched, forKey: stampKey)
        }
    }

    private func loadCachedServers() -> [CMServer]? {
        guard let data = defaults.data(forKey: cacheKey), data.count <= 131072,
              let cached = try? JSONDecoder().decode([CMServer].self, from: data) else {
            return nil
        }
        // A legacy, undated list gets one bounded grace period only.
        if let date = defaults.object(forKey: stampKey) as? Date {
            guard (0..<86400).contains(Date().timeIntervalSince(date)) else { return nil }
        } else {
            let key = stampKey + ".legacy"
            let date = (defaults.object(forKey: key) as? Date) ?? Date()
            guard (0..<86400).contains(Date().timeIntervalSince(date)) else { return nil }
            if defaults.object(forKey: key) == nil { defaults.set(date, forKey: key) }
        }
        var list = Array(cached.filter(Self.valid).prefix(128))
        if let recent = defaults.string(forKey: goodKey), let i = list.firstIndex(where: { $0.endpoint == recent }) {
            let candidate = list.remove(at: i)
            list.insert(candidate, at: 0)
        }
        return list.isEmpty ? nil : list
    }
}
