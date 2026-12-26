// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Only immutable, non-executable resources in this particular public
/// depot may be fetched lazily. Install and launch check the same list.
enum DeckMacPacks {
    static let build = DeckMacJIT.baldursGate.build
    static let prefix = build.bundle + "/Contents/Data/"
    static let files = Dictionary(uniqueKeysWithValues: sizes.map { (prefix + $0.key, $0.value) })
    private static let sizes: [String: UInt64] = [
        "Gustav.pak": 13_148_092_947,
        "Localization/English_Animations.pak": 5_125_344_433,
        "Localization/Voice.pak": 15_159_583_569,
        "Models.pak": 8_920_746_612,
        "SharedSounds.pak": 10_859_554_561,
        "Textures.pak": 4_293_034_456,
        "Textures_1.pak": 4_294_805_696,
        "Textures_2.pak": 4_280_176_384,
        "VirtualTextures.pak": 4_291_452_025,
        "VirtualTextures_1.pak": 4_293_918_720,
        "VirtualTextures_10.pak": 4_288_675_840,
        "VirtualTextures_11.pak": 4_292_870_144,
        "VirtualTextures_12.pak": 4_293_918_720,
        "VirtualTextures_13.pak": 4_290_772_992,
        "VirtualTextures_14.pak": 4_291_821_568,
        "VirtualTextures_15.pak": 4_293_918_720,
        "VirtualTextures_16.pak": 4_268_752_896,
        "VirtualTextures_17.pak": 4_293_918_720,
        "VirtualTextures_18.pak": 4_292_870_144,
        "VirtualTextures_19.pak": 2_886_729_728,
        "VirtualTextures_2.pak": 4_286_578_688,
        "VirtualTextures_3.pak": 4_282_384_384,
        "VirtualTextures_4.pak": 4_282_384_384,
        "VirtualTextures_5.pak": 4_281_335_808,
        "VirtualTextures_6.pak": 4_287_627_264,
        "VirtualTextures_7.pak": 4_190_109_696,
        "VirtualTextures_8.pak": 4_288_675_840,
        "VirtualTextures_9.pak": 4_290_772_992,
    ]
    static let bytes = sizes.values.reduce(0, +)
    static let edition = "macos-demand"
    static let field = "iDeckMacPacks"
    static let marker = "steam-v1"
    static let reserve: UInt64 = 4 << 30

    /// Count whole filesystem blocks. Multiplying the free-block count
    /// by the block size can overflow, even for a small request.
    static func canStore(bytes: UInt32, blockSize: UInt32, availableBlocks: UInt64) -> Bool {
        guard blockSize > 0, bytes > 0 else { return false }
        let unit = UInt64(blockSize)
        return availableBlocks >= (reserve + UInt64(bytes) + unit - 1) / unit
    }

    // LSPK v18 file lists for this exact depot. Each ends at EOF. Split
    // volumes have no index. A fixed tail both wastes space on splits and
    // makes the game's UI thread fetch the long localization lists serially.
    static let indexBytes: [String: UInt64] = [
        prefix + "Gustav.pak": 4_566_187,
        prefix + "Localization/English_Animations.pak": 28_247_497,
        prefix + "Localization/Voice.pak": 13_468_265,
        prefix + "Models.pak": 5_829_580,
        prefix + "SharedSounds.pak": 3_940_761,
        prefix + "Textures.pak": 344_432,
        prefix + "VirtualTextures.pak": 678_993,
    ]

    // The catalogue has depot totals but no Steam chunk boundaries. Budget
    // a 1 MiB header per volume and a total of one extra chunk per span
    // for partial blocks on either side. The installer uses exact lengths.
    static let estimatedCache: UInt64 = {
        var bytes = indexBytes.values.reduce(0, +) + (UInt64(files.count + indexBytes.count) << 20)
        for spans in startup.values {
            for span in spans { bytes += span.upperBound - span.lowerBound + (1 << 20) }
        }
        return bytes
    }()
    static let suggestedFree = Int64(6_200_000_000 + estimatedCache + reserve)

    /// Select the whole chunk on any overlap. Keep the search logarithmic
    /// when resolving the entire 150 GB manifest on the phone.
    static func preload(_ file: String, offset: UInt64, length: UInt32) -> Bool {
        guard let size = files[file], length > 0, offset < size, UInt64(length) <= size - offset
        else { return false }
        let end = offset + UInt64(length)
        if offset == 0 || size - end < (indexBytes[file] ?? 0) { return true }
        guard let spans = startup[file] else { return false }
        var low = 0, high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].upperBound <= offset { low = mid + 1 } else { high = mid }
        }
        return low < spans.count && spans[low].lowerBound < end
    }
}

/// Offsets in a Steam file are not necessarily aligned, equally sized or
/// in order. Keep the original indices for the Steam install journal.
struct DeckMacChunkIndex: Sendable {
    private let starts: [UInt64]
    private let indices: [Int]
    let size: UInt64

    init?(size: UInt64, spans: [(offset: UInt64, length: UInt32)]) {
        guard size > 0, size <= Int64.max, !spans.isEmpty, spans.count <= 262_144 else { return nil }
        let sorted = spans.indices.sorted { spans[$0].offset < spans[$1].offset }
        var next: UInt64 = 0
        for i in sorted {
            let part = spans[i]
            guard part.offset == next, (1...(8 << 20)).contains(part.length) else { return nil }
            next += UInt64(part.length)
        }
        guard next == size else { return nil }
        self.size = size
        starts = sorted.map { spans[$0].offset }
        indices = sorted
    }

    func intersecting(offset: UInt64, length: UInt64) -> ArraySlice<Int>? {
        guard offset <= size, length <= size - offset else { return nil }
        if length == 0 { return [] }
        func containing(_ position: UInt64) -> Int {
            var low = 0, high = starts.count
            while low + 1 < high {
                let middle = low + (high - low) / 2
                if starts[middle] > position { high = middle } else { low = middle }
            }
            return low
        }
        return indices[containing(offset)...containing(offset + length - 1)]
    }
}

// Startup reads for BG3 public build 27290467 on iPhone 17. Half-open MiB
// intervals from the start of each named file, coalescing one-MiB gaps.
// They are download hints only. Version selection, byte boundaries and
// integrity are enforced independently against the user's Steam manifest.
extension DeckMacPacks {
    static let startup: [String: [Range<UInt64>]] = {
        var result: [String: [Range<UInt64>]] = [:]
        func add(_ name: String, _ spans: [Range<Int>]) {
            let path = prefix + name
            guard let size = files[path] else { return }
            result[path] = spans.map { (UInt64($0.lowerBound) << 20)..<min(size, UInt64($0.upperBound) << 20) }
        }
        add("Gustav.pak", [
            8365..<8377, 8379..<8384, 8396..<8401, 8405..<8423, 11139..<11164, 11167..<11169, 11171..<11182,
            11184..<11190, 11197..<11203, 11205..<11206, 11212..<11214, 11216..<11219, 11221..<11222,
            11225..<11226, 11234..<11235, 11237..<11240, 11245..<11247, 11253..<11256, 11265..<11266,
            11268..<11272, 11279..<11283, 11286..<11290, 11330..<11357, 11360..<11361, 11364..<11380,
            11384..<11391, 11394..<11398, 11400..<11404, 11407..<11411, 11415..<11416, 11424..<11428,
            11433..<11434, 11450..<11454, 11479..<11480, 11491..<11502, 11505..<11506, 11510..<11517,
            11519..<11528, 11532..<11533, 11535..<11543, 11545..<11552, 11554..<11571, 11580..<11581,
            11595..<11596, 11602..<11612, 11614..<11619, 11622..<11623, 11629..<11633, 11640..<11641,
            11651..<11652, 11656..<11657, 11663..<11675, 11679..<11680, 11690..<11691, 11694..<11701,
            11703..<11705, 11710..<11712, 11715..<11719, 11721..<11723, 11731..<11756, 11758..<11759,
            11763..<11764, 11766..<11772, 11777..<11782, 11788..<11789, 11793..<11795, 11807..<11808,
            11826..<11827, 11830..<11832, 11835..<11838, 11841..<11847, 11857..<11859, 11863..<11864,
            11874..<11875, 11879..<11882, 11999..<12001, 12009..<12017, 12150..<12178, 12433..<12434,
            12532..<12535,
        ])
        add("Localization/Voice.pak", [
            14443..<14445,
        ])
        add("Models.pak", [
            10..<12, 54..<55, 60..<61, 101..<102, 118..<119, 219..<220, 238..<239, 266..<267, 301..<303,
            411..<413, 535..<539, 571..<572, 644..<646, 654..<655, 1088..<1089, 1127..<1129, 1216..<1218,
            2082..<2084, 2106..<2107, 2196..<2197, 2258..<2259, 2498..<2499, 2825..<2827, 2866..<2868,
            2878..<2880, 3030..<3032, 3079..<3081, 3167..<3168, 3219..<3221, 3224..<3228, 3233..<3234,
            3237..<3238, 3342..<3343, 3429..<3430, 3449..<3452, 3455..<3456, 3458..<3459, 3468..<3471,
            3483..<3484, 3486..<3487, 3499..<3514, 3519..<3521, 3544..<3545, 3549..<3550, 3552..<3553,
            3621..<3624, 3626..<3630, 3632..<3637, 3641..<3644, 3958..<3960, 3965..<3966, 3969..<3971,
            3975..<3976, 4016..<4021, 4025..<4026, 4030..<4031, 4172..<4174, 4229..<4230, 4240..<4242,
            4494..<4497, 4564..<4566, 4569..<4570, 5090..<5091, 5240..<5242, 5244..<5245, 5286..<5287,
            5366..<5367, 5528..<5529, 5575..<5576, 5614..<5616, 5630..<5631, 5691..<5692, 5702..<5706,
            5714..<5721, 5750..<5758, 5770..<5775, 5818..<5819, 5843..<5844, 6012..<6016, 6032..<6033,
            6056..<6057, 6342..<6344, 6348..<6351, 6366..<6367, 6369..<6373, 6467..<6468, 6503..<6506,
            6581..<6582, 7271..<7276, 7335..<7337, 7339..<7340, 7342..<7345, 7347..<7348, 7365..<7372,
            7377..<7378, 7392..<7394, 7400..<7404, 7471..<7472, 7477..<7478, 7480..<7483, 7490..<7491,
            7507..<7508, 8491..<8493,
        ])
        add("SharedSounds.pak", [
            138..<140, 172..<178, 183..<187, 924..<948, 953..<955, 959..<962, 1001..<1077, 1698..<1715,
            1724..<1727, 1734..<1736, 1741..<1743, 1749..<1751, 1758..<1761, 1782..<1787, 1815..<1817,
            1820..<1825, 1827..<1829, 1866..<1927, 1956..<1958, 1985..<1986, 1994..<1995, 2005..<2006,
            2062..<2109, 3641..<3647, 5243..<5245, 5247..<5249, 5254..<5255, 5258..<5259, 5264..<5269,
            10351..<10353,
        ])
        add("Textures.pak", [
            0..<4, 10..<23, 27..<29, 320..<325, 330..<332, 338..<340, 358..<360, 366..<376, 381..<388,
            413..<420, 703..<716, 748..<750, 965..<969, 1436..<1449, 1530..<1532, 2022..<2024, 2028..<2030,
            2035..<2041, 2238..<2239, 2774..<2786, 2952..<2956, 3003..<3008, 3045..<3046,
        ])
        add("Textures_1.pak", [
            375..<378, 519..<523, 570..<574, 622..<637, 669..<671, 674..<680, 683..<685, 693..<695, 699..<703,
            718..<719, 741..<745, 769..<772, 774..<831, 1103..<1107, 1669..<1671, 1685..<1686, 1689..<1694,
            1722..<1723, 1738..<1740, 1752..<1754, 1757..<1758, 1766..<1767, 1774..<1776, 1780..<1783,
            1796..<1797, 1805..<1806, 1823..<1825, 1838..<1840, 1973..<1974, 2010..<2012, 2016..<2017,
            2023..<2027, 2031..<2038, 2048..<2061, 2069..<2071, 2095..<2101, 2159..<2168, 2388..<2390,
            2607..<2614, 2622..<2624, 2666..<2677, 2715..<2717, 2723..<2733, 2777..<2781, 2786..<2789,
            2805..<2807, 2816..<2819, 2881..<2885, 2887..<2907, 2936..<2938, 2946..<2952, 3003..<3007,
            3072..<3076, 3149..<3151, 3162..<3165, 3167..<3169, 3229..<3232, 3242..<3264, 3291..<3320,
            3333..<3337, 3547..<3597,
        ])
        add("Textures_2.pak", [
            439..<440, 486..<508, 1168..<1203, 1291..<1297, 1299..<1312, 1375..<1389, 1392..<1403, 1960..<1961,
            1981..<1982, 2679..<2681, 2695..<2705, 2720..<2732, 2821..<2824, 2839..<2842, 2926..<2932,
            2944..<2950, 3112..<3113, 3299..<3300, 3600..<3602, 3626..<3627, 3658..<3662, 3670..<3677,
            3734..<3738,
        ])
        add("VirtualTextures.pak", [
            0..<8, 73..<79, 575..<579, 671..<673, 683..<686, 1924..<1926, 3216..<3218,
        ])
        add("VirtualTextures_1.pak", [
            567..<568, 613..<614, 661..<662, 683..<684, 687..<688, 713..<714, 729..<730, 736..<737, 741..<744,
            750..<751, 755..<777, 837..<843, 903..<904, 1905..<1907, 2327..<2331, 2645..<2647, 2649..<2653,
            3258..<3259, 3429..<3430, 4074..<4082, 4086..<4090,
        ])
        add("VirtualTextures_10.pak", [
            104..<105, 490..<491, 570..<571, 1709..<1710, 2380..<2381, 2944..<2945, 3432..<3435, 3612..<3613,
            3629..<3630, 3638..<3639, 3652..<3653, 3659..<3660, 3681..<3682, 3690..<3691, 3710..<3712,
            3724..<3725, 3729..<3730, 3732..<3733, 3745..<3748, 3750..<3751, 3764..<3766, 3775..<3776,
            3779..<3780, 3784..<3785, 3793..<3794, 3796..<3799, 3801..<3803, 3805..<3809, 3812..<3828,
            3898..<3904, 3979..<3982,
        ])
        add("VirtualTextures_11.pak", [
            1003..<1007, 1094..<1109, 1177..<1192, 2220..<2223, 3597..<3605, 3609..<3611, 3964..<3965,
        ])
        add("VirtualTextures_12.pak", [
            176..<180, 490..<491, 493..<496, 498..<503, 878..<879, 929..<930, 938..<939, 949..<953, 991..<992,
            996..<997, 999..<1000, 1002..<1003, 1007..<1011, 1013..<1016, 1024..<1027, 1029..<1030, 1036..<1044,
            1046..<1066, 1129..<1136, 1261..<1262, 2187..<2188, 2259..<2261, 2303..<2306,
        ])
        add("VirtualTextures_13.pak", [
            1725..<1726, 1730..<1732, 1934..<1935, 2151..<2152, 2166..<2170, 2201..<2202, 2223..<2224,
            2238..<2241, 2263..<2264, 2284..<2285, 2289..<2294, 2301..<2302, 2307..<2308, 2314..<2318,
            2320..<2335, 2396..<2402, 2948..<2961,
        ])
        add("VirtualTextures_14.pak", [
            2578..<2579, 2640..<2642, 2666..<2668, 2688..<2689, 2695..<2697, 2702..<2717, 2782..<2789,
            4083..<4086,
        ])
        add("VirtualTextures_15.pak", [
            438..<439, 452..<454, 688..<689, 2027..<2030, 2205..<2209, 3315..<3318, 3647..<3648, 3669..<3671,
            3682..<3683, 3697..<3698, 3714..<3715, 3721..<3724, 3733..<3736, 3741..<3742, 3751..<3752,
            3754..<3755, 3771..<3772, 3781..<3783, 3785..<3791, 3794..<3796, 3799..<3814, 3878..<3884,
        ])
        add("VirtualTextures_16.pak", [
            1742..<1746, 2038..<2042, 2503..<2511, 2917..<2929,
        ])
        add("VirtualTextures_17.pak", [
            764..<765, 821..<823, 832..<837, 849..<850, 859..<860, 873..<875, 883..<890, 893..<894, 896..<897,
            900..<901, 903..<920, 981..<987, 1968..<1974, 2140..<2143, 3012..<3028, 3224..<3227,
        ])
        add("VirtualTextures_18.pak", [
            1133..<1134, 1136..<1137, 1140..<1143, 1145..<1146, 1148..<1150, 1249..<1256, 1261..<1274,
            1299..<1305, 1308..<1310, 1658..<1659, 1673..<1674, 1679..<1680, 1686..<1688, 1691..<1692,
            1703..<1705, 1709..<1713, 1716..<1718, 1720..<1721, 1733..<1734, 1736..<1748, 1752..<1768,
            1829..<1835, 3727..<3728,
        ])
        add("VirtualTextures_19.pak", [
            835..<836, 1062..<1063, 1267..<1269, 1271..<1272, 1668..<1672, 1897..<1900, 2001..<2002,
            2008..<2010, 2367..<2379, 2619..<2620, 2629..<2630, 2678..<2679, 2686..<2687, 2691..<2692,
            2694..<2696, 2705..<2706, 2709..<2710, 2725..<2726, 2729..<2734, 2737..<2739, 2744..<2753,
        ])
        add("VirtualTextures_2.pak", [
            215..<216, 711..<712, 965..<966, 1004..<1005, 1029..<1030, 1046..<1047, 1055..<1056, 1060..<1061,
            1066..<1067, 1083..<1084, 1092..<1098, 1109..<1111, 1113..<1117, 1120..<1122, 1124..<1127,
            1129..<1148, 1212..<1217, 1444..<1445, 1489..<1496, 1767..<1771, 1777..<1780, 1807..<1808,
            2549..<2564, 2671..<2686, 2840..<2841, 2883..<2898, 3566..<3567,
        ])
        add("VirtualTextures_3.pak", [
            241..<242, 934..<950, 1332..<1341, 1795..<1796, 1852..<1854, 1857..<1859, 1864..<1867, 1885..<1886,
            1893..<1894, 1904..<1905, 1907..<1913, 1919..<1922, 1926..<1928, 1933..<1936, 1938..<1941,
            1943..<1946, 1948..<1962, 2026..<2031, 2191..<2195, 3499..<3540,
        ])
        add("VirtualTextures_4.pak", [
            495..<499, 501..<503, 506..<508, 2507..<2508, 2564..<2565, 2571..<2573, 2600..<2601, 2608..<2609,
            2613..<2614, 2616..<2617, 2622..<2623, 2630..<2631, 2634..<2635, 2644..<2645, 2647..<2671,
            2735..<2741, 3243..<3259, 3449..<3451, 3616..<3617,
        ])
        add("VirtualTextures_5.pak", [
            81..<82, 430..<431, 1355..<1369, 1397..<1399, 1401..<1407, 1510..<1512, 1615..<1623, 1625..<1626,
            1907..<1911, 2755..<2758, 3429..<3430, 3438..<3439, 3467..<3468, 3486..<3487, 3509..<3510,
            3524..<3525, 3532..<3533, 3549..<3550, 3558..<3559, 3565..<3566, 3570..<3571, 3574..<3575,
            3581..<3582, 3586..<3587, 3594..<3595, 3600..<3601, 3606..<3608, 3614..<3623, 3625..<3648,
            3712..<3718,
        ])
        add("VirtualTextures_6.pak", [
            163..<167, 1631..<1635, 1637..<1647, 1673..<1678, 2445..<2446, 2458..<2460, 3306..<3325,
            3698..<3700,
        ])
        add("VirtualTextures_7.pak", [
            910..<911, 931..<932, 961..<962, 967..<968, 985..<987, 997..<998, 1005..<1008, 1013..<1015,
            1017..<1039, 1102..<1109, 1766..<1769, 3777..<3778,
        ])
        add("VirtualTextures_8.pak", [
            444..<445, 1944..<1946, 2130..<2131, 2173..<2174, 2185..<2189, 2222..<2224, 2227..<2228,
            2234..<2238, 2268..<2273, 2281..<2294, 2356..<2363,
        ])
        add("VirtualTextures_9.pak", [
            239..<240, 422..<424, 1504..<1505, 1804..<1822, 2698..<2699, 2701..<2702, 2722..<2724, 2749..<2750,
            2753..<2754, 2766..<2767, 2796..<2797, 2804..<2805, 2813..<2814, 2817..<2818, 2824..<2825,
            2831..<2832, 2853..<2854, 2857..<2865, 2871..<2886, 2953..<2958, 3813..<3816,
        ])
        return result
    }()
}
