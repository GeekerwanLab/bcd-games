// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import Darwin

/// The host chooses both the runtime and the executable. Neither an
/// appmanifest nor a cached Steam catalog can add a JIT profile.
enum DeckMacJIT: UInt32, CaseIterable, Sendable {
    case cyberpunk = 1091500
    case baldursGate = 1086940
    case hades = 1145350

    var build: DeckMacGame.Build {
        switch self {
        case .hades:
            return .init(appID: rawValue, buildID: 25481925, depotID: 1145355,
                         manifestID: 6074399018039939872, bundle: "Hades II.app")
        case .cyberpunk:
            return .init(appID: rawValue, buildID: 27201887, depotID: 2060314,
                         manifestID: 8032825071137838012, bundle: "Cyberpunk2077.app")
        case .baldursGate:
            return .init(appID: rawValue, buildID: 27290467, depotID: 1419660,
                         manifestID: 5468883675204510539, bundle: "Baldur's Gate 3.app")
        }
    }

    static func profile(_ build: DeckMacGame.Build) -> Self? {
        guard let profile = Self(rawValue: build.appID), profile.build == build else { return nil }
        return profile
    }

    /// 2077 publishes the application and base data in separate depots.
    /// Don't pin the user's language or optional DLC.
    var additionalDepots: [UInt32: UInt64] {
        self == .cyberpunk ? [1460472: 3451253398464153002] : [:]
    }

    var executable: String {
        switch self {
        case .cyberpunk: return "Cyberpunk2077"
        case .baldursGate: return "Baldur's Gate 3"
        case .hades: return "Hades II"
        }
    }
    var mainPath: String { "\(build.bundle)/Contents/MacOS/\(executable)" }

    // The measured space includes the main image, carried libraries and
    // alignment. The native loader independently computes and checks it.
    var imageBytes: Int {
        switch self {
        case .cyberpunk: return 202_883_072
        case .baldursGate: return 296_730_624
        case .hades: return 136_790_016
        }
    }
    var poolBytes: Int { DeckMacCodeSpace(imageBytes: imageBytes)!.poolBytes }

    func fits(pool: Int, gap: Int?, secondGap: Int?) -> Bool {
        DeckMacCodeSpace(imageBytes: imageBytes)?.fits(pool: pool, gap: gap, secondGap: secondGap) == true
    }

    // SHA-256 of the original Steam files, including universal containers.
    // Nothing here is generated from games on the build machine.
    private var fingerprints: [String: String] {
        switch self {
        case .hades:
            return [
                "Resources/Base.lproj/MainMenu.nib": "e2e31df40f283e1b1673a683379d1a2750b51359dcd998050b6aca60bd0cddd4",
                "Frameworks/Backtrace.framework/Backtrace": "3112d9d0b9008da5937b8ab9a5ab77108863b82462211e9b1f0edb3867af6356",
                "Frameworks/SDL2.framework/SDL2": "bc96277325b2e1dc75a13cf70f5ddcf63005d29e93f54a8b7adc7f5c3c017b91",
                "Frameworks/Backtrace.framework/Versions/A/Backtrace": "3112d9d0b9008da5937b8ab9a5ab77108863b82462211e9b1f0edb3867af6356",
                "Frameworks/SDL2.framework/Versions/A/SDL2": "fe28a349bce4ae7a58f60367491306e9fa5a6bb338673c6cd96e505c87cf7e03",
                "Frameworks/libBink2MacArm64.dylib": "cd026199bd571a3bf65098259b5d05fe02cdbb40b3fb876dba193e8836298a3d",
                "Frameworks/libEOSSDK-Mac-Shipping.dylib": "f5bc8034f7ddde0503b53a580d484959de5e71c578b93de7af4596fb0d1e1b98",
                "Frameworks/libfmod.dylib": "3099ddc26266f1cd79a75dc6959b100f4e15e22ee18180299398d15d463a7bd0",
                "Frameworks/libfmodstudio.dylib": "0f3bcb223be93e54ce212a5871c548efb5832c1090731d4c620c4e0bb487ff47",
                "Frameworks/libsdkencryptedappticket.dylib": "201dcc94402cfe8a40bf4b8e07182c1b0f20512d7eaf24dd407fb3251ae376cb",
                "Frameworks/libsteam_api.dylib": "5f6a6fffdbc3d927d9b5c5ace6e1f0e5524fef5a7f9bef030b87c1d36e92deaf",
                "Info.plist": "5d72bc32f18ba6511be3c68b2590a815d42f013e4cf55ed4e5d9f92735e8b667",
                "MacOS/Hades II": "933a2db2251a3fddd70900016f323338690235c7b3aae63edd4a78ca18c3bfe3",
            ]
        case .cyberpunk:
            return [
                "Info.plist": "1d7affe08350588841953e244d4b896c3f862a17b0e32d3aa05111aece36e14b",
                "MacOS/Cyberpunk2077": "f6b0dc72065b6c3c22026b7b6348fae02a3f078e8d1859c42d58b8da106575d7",
                "Frameworks/libBink2MacArm64.dylib": "761ca5d043eaddbce9f6dfe401b8c9f67b55b3f998f9cf0acca1d6074435ce67",
                "Frameworks/libGameServicesSteam.dylib": "bf0d29ebb57b47761d05df537ca370958605b5392aa6358c040e001bfce4b8c6",
                "Frameworks/libREDGalaxy64.dylib": "3ff7c1ec648241c3f6a12166e5d4ed5476e115d02965aa7d5d4023261e95ce05",
                "Frameworks/libsteam_api.dylib": "259a707d3dce532b9998885a8450f55382f8cbac45d31d50d53e836bcdb364e9"
            ]
        case .baldursGate:
            return [
                "Info.plist": "892b1717f16445506c37ed7aafdd5a5b3ca27ff3209fbc537324208fb745a579",
                "MacOS/Baldur's Gate 3": "043b073a3586bbf806da0dc2bee53a582f8c18306dedbba1221a14eef836cd59",
                "Frameworks/HttpClient.framework/Versions/A/HttpClient": "5ca2de2db9eb75e34f8639b8cc3f9900279dedc0f7b7826b04b9cf93d11ae275",
                "Frameworks/PlayFabCore_macOS.framework/Versions/A/PlayFabCore_macOS": "9a4f3b3f84c6893f7c2c7b79ca816e414344c0119b4088c1b1f0009745d98724",
                "Frameworks/PlayFabPartyMac.framework/Versions/A/PlayFabPartyMac": "e481c1d20f9aae9ed3cd855bbd6cff3b69faa8a885aec7a08bf4bc373460cc31",
                "Frameworks/PlayFabServices_macOS.framework/Versions/A/PlayFabServices_macOS": "d57ee88c8bc32f24eeac1cc71a2969704da079fa34a101557c17efdf5f231cb9",
                "Frameworks/discord_game_sdk.dylib": "b6634e92aa6c0404ae87fa2e405869112bea45f9695e8fced92113520ae31499",
                "Frameworks/libBink2Mac.dylib": "bfb28cc12b8ddf33cfcd225e767923b7415faa9e7546a1b0a514fbf5250a4f78",
                "Frameworks/libOsiris.dylib": "e90757f4907c8f66dac0c4d57f97321d28a5fc06dd07d9992cd8b059409ac352",
                "Frameworks/libsteam_api.dylib": "f18686eb9e71766f0fdf56b8a5fa76b6052868a437679df5b282848b65ac7b5e"
            ]
        }
    }

    private var assets: [String: Int] {
        switch self {
        case .hades:
            return [
                "Hades II.app/Contents/Resources/Content/Scripts/Main.lua": 15946,
                "Hades II.app/Contents/Resources/Content/Game/Audio.sjson": 9757,
                "Hades II.app/Contents/Resources/Content/Shaders/Metal/bin/AA3D.shader": 43,
                "Hades II.app/Contents/Resources/Content/Shaders/Metal/bin/ZOnly.vert": 4933,
                "Hades II.app/Contents/Resources/Content/packagever": 9,
            ]
        case .cyberpunk:
            return ["archive/Mac/content/basegame_1_engine.archive": 1_733_148_672,
                    "archive/Mac/content/basegame_2_mainmenu.archive": 307_200]
        case .baldursGate:
            let data = build.bundle + "/Contents/Data/"
            return [data + "Game.pak": 1_117_124_884, data + "Gustav.pak": 13_148_092_947,
                    data + "Shared.pak": 159_042_022]
        }
    }

    /// Run off the main thread before requesting a JIT session. Do not hash
    /// hundreds of GB of game content again after the Steam install check.
    func verify(in directory: URL, onDemand: Bool = false) -> Bool {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let contents = root.appendingPathComponent(build.bundle + "/Contents")
        guard let file = DeckMacBundle.executable(in: root, bundle: build.bundle),
              file.path == root.appendingPathComponent(mainPath).path,
              DeckMacBundle.isArmMacExecutable(file) else { return false }
        // If an ACF was lost or replaced, never run a sparse installation
        // with ordinary read calls, which would silently return zeros.
        guard !onDemand || self == .baldursGate else { return false }
        if self == .baldursGate && !onDemand {
            for (name, bytes) in DeckMacPacks.files {
                let url = root.appendingPathComponent(name)
                guard DeckMacBundle.isRegularFile(url, under: root),
                      Self.complete(url, size: Int64(bytes)) else { return false }
            }
        }
        for (name, bytes) in assets {
            let url = root.appendingPathComponent(name)
            guard DeckMacBundle.isRegularFile(url, under: root),
                  (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes else { return false }
        }
        for (name, expected) in fingerprints {
            let url = contents.appendingPathComponent(name)
            guard DeckMacBundle.isRegularFile(url, under: root) else { return false }
            // Hades II packages two separate regular files for each
            // of its frameworks. Both copies are pinned above. BG3 uses
            // the standard root link to the versioned framework image.
            if self == .baldursGate, name.contains(".framework/Versions/A/") {
                let framework = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let link = framework.appendingPathComponent(url.lastPathComponent)
                guard link.resolvingSymlinksInPath().path == url.path else { return false }
            }
            guard Self.sha256(url) == expected else { return false }
        }
        return true
    }

    static func complete(_ url: URL, size: Int64) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == size, info.st_mode & S_IFMT == S_IFREG else { return false }
        let hole = lseek(fd, 0, SEEK_HOLE)
        if hole >= 0 { return hole == size }
        return info.st_blocks >= (size + 511) / 512
    }

    private static func sha256(_ file: URL) -> String? {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            // Bound autoreleased buffers as well as the Swift Data copies.
            // A single executable can be several hundred megabytes.
            while try autoreleasepool(invoking: {
                guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }) {}
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        } catch { return nil }
    }
}

/// One contiguous image region for the main executable and its transitive
/// dependencies. Wine's pool may span holes, a native Mac executable cannot.
struct DeckMacCodeSpace: Equatable, Sendable {
    static let limit = 512 << 20
    let imageBytes: Int

    init?(imageBytes: Int) {
        guard (1...Self.limit).contains(imageBytes) else { return nil }
        self.imageBytes = imageBytes
    }

    var poolBytes: Int { (imageBytes + (1 << 20) - 1) & ~((1 << 20) - 1) }

    func fits(pool: Int, gap: Int?, secondGap: Int?) -> Bool {
        pool >= imageBytes && (gap ?? pool) >= imageBytes && (secondGap ?? pool) >= imageBytes
    }
}
