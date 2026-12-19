import Foundation

enum FirmwareProfile: String, CaseIterable, Identifiable {
    case mzmix2024 = "MZMIX2024"
    case mz3_30 = "MZ3 30"
    case fz330 = "FZ330"
    case mmax2 = "Mmax2 110P"
    case mzmix25 = "MZ MIX 25"
    case f2z110 = "F2z 110"
    case f2z110max = "F2z 110 Max"
    case cz90 = "Cz90"
    case fz3_110 = "Fz3 110"
    case mmax110mk2 = "MMax110MK2"
    case mzmax2025 = "MZMAX2025"
    case nzmix = "NZMIX"
    case f90m = "F90M / 老款 FZMix"
    case vzmix = "VZ MIX"
    case mz1_30 = "MZ1 30"

    var id: String { rawValue }

    var isMzMix: Bool { self == .mzmix2024 }
    /// 2.7.9 起：TFT v342 属于 F2z 110；F2z 110 Max 没有 TFT，也没有救砖包。
    var hasTFT: Bool { isMzMix || self == .f2z110 || self == .mz3_30 || self == .fz330 || self == .mzmax2025 || self == .fz3_110 }

    var subtitle: String {
        switch self {
        case .mzmix2024: return "原电压源 0xB1"
        case .mz3_30: return "Mz3 30 v2.37.8412"
        case .fz330: return "FZ330 DIS 61358"
        case .mmax2: return "Mmax2 110P v6.4.1"
        case .mzmix25: return "MZ MIX 25 v3.1.5"
        case .f2z110: return "F2z 110 v865"
        case .f2z110max: return "F2z 110 Max v2401"
        case .cz90: return "Cz90 DIS v1323"
        case .fz3_110: return "Fz3 110 DIS v14.1.11"
        case .mmax110mk2: return "MMax110 MK2 原厂恢复"
        case .mzmax2025: return "MZMAX2025 候选"
        case .nzmix: return "NZMIX V1.3.14"
        case .f90m: return "F90M 解速 v2.5.11"
        case .vzmix: return "VZ MIX v3.2.7"
        case .mz1_30: return "MZ1 30 v2.0.4"
        }
    }

    var isThirdPartySpeed: Bool {
        self == .mmax2 || self == .mzmix25 || self == .nzmix || self == .f90m || self == .vzmix || self == .mz1_30
    }

    var hasStock: Bool { true }
    /// MMax110 MK2 上游只提供原厂恢复包，没有单独的解速固件
    var hasSpeed: Bool { self != .mmax110mk2 }
}

struct FirmwareAsset {
    let fileName: String
    /// 原始 .bin（TEA 加密包）的 SHA-256，与上游发布一致
    let sha256: String
    /// 包里实际存放的明文的 SHA-256（写入前会重新加密并核对上面那个值）
    let plainSha256: String
    let size: Int
    let label: String
    let thirdParty: Bool
    /// true = 这个包解不开（非本机 TEA key），按上游原始字节原样发送，只校验 SHA-256
    var passthrough: Bool = false

    /// App 内保存的是解密后的固件，写入前再加密；这样 IPA 能被 zip 正常压缩。
    /// 透传资产仍然存 .bin 原文件。
    var plainFileName: String {
        passthrough ? fileName : fileName.replacingOccurrences(of: ".bin", with: ".fw")
    }
}

enum FirmwareCatalog {
    // MARK: DIS

    static let disStock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin",
        sha256: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5",
        plainSha256: "d33ab53e4343065c5214abf21a8ba7319beacf0eb8dba7a7cc732280bf66ffdd",
        size: 385_024, label: "DIS 原厂 MZMIX2024", thirdParty: false
    )

    static let disSpeed = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_speed.bin",
        sha256: "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973",
        plainSha256: "6864c13fe5e253f295b98e1db874fe0aff40a6f3b6c40a45636c937f0d159e66",
        size: 385_024, label: "DIS 显示解锁（仅速度显示）", thirdParty: false
    )





    // MARK: FZ330（上游 2.8.0）

    static let fz330Stock = FirmwareAsset(
        fileName: "FZ330_DIS_61358_stock.bin",
        sha256: "87b9c481a582a1d8f7ee98728470778fda569b98ef75d44415e075ffdbc2d86d",
        plainSha256: "1f17d6fc5908736683c5d0068b44f0d1ce10156c7677d5d536a005b82aa265c6",
        size: 404_728, label: "FZ330 原厂 61358", thirdParty: false
    )

    static let fz330Speed = FirmwareAsset(
        fileName: "FZ330_DIS_61358_speed_v4.bin",
        sha256: "911364703f9833233b3b25f21ce02428cae53942d85f029fe1f1bcb85bf0f7f0",
        plainSha256: "8e9ace1113f162046eda364522d64073965e8f18ae2acbc5de0815a2a5d2c99a",
        size: 404_728, label: "FZ330 显示解速 v4", thirdParty: false
    )

    /// 独立灯效固件 v14 TFT R4：仅用于 MZMIX2024 的 DIS v601，刷完才有 F2/F3 的灯光设置。
    /// 来源：安卓 NinebotDebug v2.9.1。与 TFT 实用菜单 v19.4 是配套组合，
    /// 只刷其中一个会导致车辆设置菜单通讯异常，两个都要刷。
    static let lightingFirmware = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_Settings_TFT_R4_blueEncrypt.bin",
        sha256: "77c36de59ecd2dcea6e660bf70fddbd4611982922536879fa5ba96feeff4fd5c",
        plainSha256: "4a15bcbc9deaf585941c1e9549d778d81f8f53532e4b2418e7539b7cd3e01fce",
        size: 392968, label: "DIS 菜单配套固件 v14 TFT R4", thirdParty: false
    )

    /// 自用魔改 R4：以官方 v14 TFT R4 为基底，叠加灯效 v5 的 53 字节改动
    /// （紫色爆闪配色 + 解 25 等）。与官方 R4 的改动零冲突，新生包见 ANDROID-TRACK.md。
    static let lightingFirmwareMagicR4 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_Settings_TFT_R4_unlock25_v5_blueEncrypt.bin",
        sha256: "fc17d57970451c148ef002bf2ad15c96597e96c5171990615862db67e91b9f4b",
        plainSha256: "c3052a99ab95e0a0eae3566a3347ae6bce5647eb730b64c7a7636a48f26cb8e2",
        size: 392968, label: "魔改 R4（紫闪+解25）v5", thirdParty: true
    )

    /// 自用魔改 v5：v14 Settings 基底 + 53 字节（紫/黄配色、25 解锁默认开、爆闪 5700W/90%）。
    /// 配 TFT 功率面板 v17，是 R4 之前的老组合；与魔改 R4 是同一套参数、不同基底。
    static let lightingFirmwareMagicV5 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_unlock25_v5_blueEncrypt.bin",
        sha256: "6282736f715bd5a2028e4f1e9a11b3ee30831a8a4e4483b4991d70c1ef0b51da",
        plainSha256: "1f981ea69d4e37cbb04d43bed87e67357bd9b9c12418c168a57f7da095efe0af",
        size: 392968, label: "魔改 v5（紫闪+解25）配 TFT v17", thirdParty: true
    )

    /// v14 Settings（2.9.0 世代，配 TFT v17）：已被 TFT R4 版取代，保留在包里用于回滚旧组合。
    static let lightingFirmwareV14Legacy = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_Settings_blueEncrypt.bin",
        sha256: "17aa57aea3f6c1460d5287d249ea969ec3fc9bc8e2cbdb861e5659959077669a",
        plainSha256: "d62ea68701a012125b6f03f5edaeef170e57e79bd8ccb4d0f8e75f983c165432",
        size: 392968, label: "灯效固件 v14（旧组合，回滚用）", thirdParty: false
    )

    // MARK: 2.8.7 新增

    /// MMax110 MK2：上游只提供原厂恢复包（2VDA 前缀）
    static let mmax110Mk2Stock = FirmwareAsset(
        fileName: "MMAX110_MK2_stock.bin",
        sha256: "ebfda3f868fcdd394e24c63cf28a8d69da78b1d9cd8ca5d5e1b7e5a50c9cbb86",
        plainSha256: "2bfe3a328c14d395d2e60f06c2b1bcee48c4d9224c8bf41ffd6c63b1575a08ec",
        size: 434_656, label: "MMax110 MK2 原厂恢复", thirdParty: false
    )

    // MARK: 2.8.5 新增

    static let fz3Stock = FirmwareAsset(
        fileName: "FZ3_110_DIS_v14_1_11_stock.bin",
        sha256: "6517df9504977b51fd071415f57978ce337fef766abdae7f0cdf4d25277c25d4",
        plainSha256: "131f5cce21b0cf330973b3591dd7ba081b5251005dc14740da11cc26e959cf99",
        size: 412776, label: "Fz3 110 原厂 v14.1.11", thirdParty: false
    )

    static let fz3Speed = FirmwareAsset(
        fileName: "FZ3_110_DIS_v14_1_11_speed.bin",
        sha256: "50e9ca9994b63bfc79838fe1b64b61970be5cf5f5dddf9264849f0616ccc720e",
        plainSha256: "f23a2657d01507dff7bdd0f3660e49ecb2534f785e85df8791a1c0cf54cbcab6",
        size: 412776, label: "Fz3 110 显示解速 v14.1.11", thirdParty: false
    )

    /// MZ MIX 2024 TFT 实用菜单 v19.4（安卓 v2.9.1 配套包，与 DIS v14 TFT R4 成对刷写）
    static let mzMixMenuV194 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_practical_v19_4_blueEncrypt.bin",
        sha256: "f18b363b4e31bec5e6acc3a830b90d7d8941900da47ac7914f30b1b695bedd76",
        plainSha256: "2d309bb9da2840f04d4dc0052061ee9841e0c6a743020c1ae579f22d15d60ff9",
        size: 1_812_784, label: "TFT 实用菜单 v19.4", thirdParty: false
    )

    /// MZ MIX 2024 TFT 功率面板 v17（配魔改 v5 / 灯效 v14 Settings 的旧组合）
    static let mzMixPowerPanelV17 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_power_panel_v17_blueEncrypt.bin",
        sha256: "5d0d1864988425474c3e712601915f7e7b07e0c43cdfce8267c58a31862a8310",
        plainSha256: "acd6cd037105637813da265bb7758cce4a4d38ca035280ce882a6b2faab1a3c3",
        size: 1796400, label: "TFT 功率面板 v17", thirdParty: false
    )


    // MARK: 氮气测试固件（TFT · MzMix v341 基底）

    /// 氮气动画 v55：v17 功率面板镜像 + NOS 槽动态绘制。
    /// 测试向固件，配套 DIS 用 v14 Settings 基底（魔改 v5）那一套，不是 R4 + v19.4。
    static let tftNosV55 = FirmwareAsset(
        fileName: "TFT_MzMix_v341_nos_anim_v55_blueEncrypt.bin",
        sha256: "18abfebca05588dbd115a7865f3bb1bf294c394cb46c66cd777b2f914bd330ba",
        plainSha256: "1acc848c8096fa890606d3d293d58d019923fd4094d89eed72954ced2ffccac5",
        size: 1_796_400, label: "氮气动画 v55", thirdParty: true
    )

    /// 氮气槽 v57：v17 功率面板镜像 + 15 字节补丁。status(0x22) 恒返回 2 强制走槽绘制分支，
    /// percent(0x3B) 完整透传，屏幕上出现的百分比只可能来自模块真值。
    static let tftNosV57 = FirmwareAsset(
        fileName: "TFT_MzMix_v341_nos_pt_v57_blueEncrypt.bin",
        sha256: "79c897f412627b3a91bac3497b0d3dffa67d06af7e6e381bd1d5aeec13d650bd",
        plainSha256: "c20559ab6da352f1e95e5ee110064c1b8f6412837953289ee100f0aabe26bf30",
        size: 1_796_400, label: "氮气槽 v57（直通）", thirdParty: true
    )

    // MARK: 2.9.1 新增：VZ MIX / MZ1 30（第三方用户上传）

    static let vzmixStock = FirmwareAsset(
        fileName: "VZMIX_DIS_v3_2_7_stock.bin",
        sha256: "c6fec3c61b19a26b4b8e0c13e858a9d1d9ef21780ac816309944a8869b08734c",
        plainSha256: "56dd6c62915eed07c48b383f52828cd0fd08e08f1f0f685c915030119f0f7c21",
        size: 99888, label: "VZ MIX 原厂 v3.2.7", thirdParty: true
    )

    static let vzmixSpeed = FirmwareAsset(
        fileName: "VZMIX_DIS_v3_2_7_speed.bin",
        sha256: "99d1da481d9b840d6dc93832f6f8b0e861500fe8c97161cdbf709e387fe23e62",
        plainSha256: "0a1b2aef6f24b754146feed166e5f90370ae55e8e5b7c3c21f65821f90f3d03e",
        size: 99888, label: "VZ MIX 解速 v3.2.7（第三方用户上传）", thirdParty: true
    )

    static let mz1Stock = FirmwareAsset(
        fileName: "MZ1_30_DIS_v2_0_4_stock.bin",
        sha256: "01f9ae9a0d97ad2ec249cd91a7e3d6f72966a82d85221165a961a26fa35de80b",
        plainSha256: "f834fb5624927b3e6ae8706d778dd9c277c29c097834a53d31f98f5e672e43ba",
        size: 367104, label: "MZ1 30 原厂 v2.0.4", thirdParty: true
    )

    static let mz1Speed = FirmwareAsset(
        fileName: "MZ1_30_DIS_v2_0_4_speed_kw.bin",
        sha256: "af40988b50df9ca53ca9f7d3587661e673ca4394d25ab6a44b678f5dbd1028d5",
        plainSha256: "eb8485047b1eb2c1b2c0fb96fc32a0b2b2d30f60e96aeedc968eb95af82f02de",
        size: 367104, label: "MZ1 30 解速 + KW v2.0.4（第三方用户上传）", thirdParty: true
    )

    // MARK: 2.8.4 新增（第三方上传）

    static let nzmixStock = FirmwareAsset(
        fileName: "NZMIX_DIS_v314_stock.bin",
        sha256: "3ac421aebd2fadc6026a8daa559b51108f7b76c91d9940c55c7da5866c98d380",
        plainSha256: "ee60df47c1985ae3d30fab42881c43b378d1c4472060e0b5db9b44b0ff2f3b44",
        size: 102408, label: "NZMIX 原厂 V1.3.14", thirdParty: true
    )

    /// 第三方「加速紫色爆闪解25」固件
    static let nzmixBoost = FirmwareAsset(
        fileName: "NZMIX_DIS_ThirdParty_PurpleStrobe.bin",
        sha256: "6066979f355701cf663248c2269c828cb62013d2e1369154fe588c48b19c8747",
        plainSha256: "6bfe5dcad2229a80b14159939e8dcdef51fa229c2e15ca7fdd6d604913dea7db",
        size: 102408, label: "NZMIX 加速紫色爆闪解25（第三方用户上传）", thirdParty: true
    )

    static let nzmixDisplay = FirmwareAsset(
        fileName: "NZMIX_DIS_v314_displayv4.bin",
        sha256: "d074a84e0ce663bb2f620964222ac7c4d69b177df6d53a136374b70f42503d67",
        plainSha256: "9fcc92dbf17f647a59ad0ef94f72695950831e8bee81d01b11025caf1effc063",
        size: 102_408, label: "NZMIX 显示解锁 v3.14（第三方用户上传）", thirdParty: true
    )

    /// F90M / 老款 FZMix 原厂（2.8.10 新增）
    static let f90mStock = FirmwareAsset(
        fileName: "F90M_DIS_v2_5_11_stock.bin",
        sha256: "f81b55eac73154d1d172dd04fd499adad5d2af99d95bb5639476117db5721e17",
        plainSha256: "197f56f701a15fd242031e18b0c829b640e6e97f484a795bcb25d4d8fe6cf667",
        size: 103688, label: "F90M 原厂 v2.5.11", thirdParty: false
    )

    /// F90M / 老款 FZMix：解速固件
    static let f90mSpeed = FirmwareAsset(
        fileName: "F90M_DIS_v2_5_11_speed.bin",
        sha256: "a55c25797249abb41282b1095c1d096d46562d8d8e8e663c3e4d99c56ea9a12c",
        plainSha256: "984ff4793011bc3033bc46e4097adf4b61338697dd3dbf376ac476c1743e683c",
        size: 103_688, label: "F90M 解速 v2.5.11（第三方用户上传）", thirdParty: true
    )

    // MARK: 2.8.2 新增

    static let cz90Stock = FirmwareAsset(
        fileName: "CZ90_DIS_v1323_stock.bin",
        sha256: "9d214c1871fc2f4217e8e72eb7333d0ec6d1dfb6f70e89661e22c0fe2106c88d",
        plainSha256: "8353c82b25027628ad29e04513b68507a7e497ed3da113e5459512404b0fc219",
        size: 438_024, label: "Cz90 原厂 v1323", thirdParty: false
    )

    static let cz90Speed = FirmwareAsset(
        fileName: "CZ90_DIS_v1323_speed.bin",
        sha256: "657e0498c52c3b9372eb41b84afc8543b04ec82545c63aaaa23d6df0c9bae927",
        plainSha256: "6c63cccad601be4c2c7ea2e54a4a56245835993a14377b36582335bdaa58903e",
        size: 438_024, label: "Cz90 显示解速 v1323", thirdParty: false
    )

    static let mz3TftStock = FirmwareAsset(
        fileName: "MZ3_30_TFT_v607_stock.bin",
        sha256: "3b5a729d2f7977b278bd0588fa9f93934cd593255ccc00df68ff369f127c4034",
        plainSha256: "dbeebd90d0359615e3e4f72d88ad801ffaf661161943cfe278b97d46afef039c",
        size: 4_019_008, label: "MZ3 30 TFT 原厂 v607", thirdParty: false
    )

    static let mz3TftEgg = FirmwareAsset(
        fileName: "MZ3_30_TFT_v607_egg.bin",
        sha256: "7f2810f16761186f21523a213d3c5a3bdf3430c1408f0dd57ff5a4ada0223d93",
        plainSha256: "c5ed6304fb5d93226eb434decf846a136ed922092d6d2dd4016157b86945a1b4",
        size: 3_891_272, label: "MZ3 30 TFT 彩蛋版 v607", thirdParty: false
    )

    /// 配合 0xFE 开关：刷入后才能在仪表菜单里切换速度显示。
    static let mz3SpeedToggle = FirmwareAsset(
        fileName: "MZ3_30_speed_toggle.bin",
        sha256: "2525ee29e400560ed312f5c793b0e392b3385cfd13959441069f72be44a22919",
        plainSha256: "1a800ced1f2185e8d5dba4b74e215a5d8bda9aec619fffef0c204d5629008d4a",
        size: 418_160, label: "MZ3 30 可控速度显示固件", thirdParty: false
    )

    static let mzmax2025Candidate = FirmwareAsset(
        fileName: "MZMAX2025_DIS_candidate.bin",
        sha256: "1193810dc6e84fab9ebcdbff7bb91c771389c7f80ccad8a0d03e89953274480b",
        plainSha256: "bc0aba8c5ac95298f8a19a9a6e8260a5809fc19df367591b0bfee8c60cbbee89",
        size: 412_736, label: "MZMAX2025 候选固件（未测试 · 第三方用户上传）", thirdParty: true
    )

    // MARK: 其它车型

    static let mz3Original = FirmwareAsset(
        fileName: "MZ3_30_original.bin",
        sha256: "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac",
        plainSha256: "c1a4db8538d83ac8c0790877ee755da1d52231a932b660aa1c804797c762da49",
        size: 418_104, label: "MZ3 30 原厂", thirdParty: false
    )

    static let mz3Speed = FirmwareAsset(
        fileName: "MZ3_30_speed.bin",
        sha256: "120cae28f60ea52fcf0f595800867916f84127822aebfc741eb09438649a6d24",
        plainSha256: "6175875c531330c77e03b80310c748a0a9d931c76df88285eafd40d242cba039",
        size: 418_104, label: "MZ3 30 解速（第三方用户上传）", thirdParty: true
    )

    static let mmax2Stock = FirmwareAsset(
        fileName: "MMAX2_110P_stock.bin",
        sha256: "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c",
        plainSha256: "3b3ebe33396ea39e0529ac39dc2a2165ddc9dd9dc9528ee0065de59e8d479f1d",
        size: 431_312, label: "Mmax2 110P 原厂", thirdParty: false
    )

    static let mmax2Speed = FirmwareAsset(
        fileName: "MMAX2_110P_speed.bin",
        sha256: "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641",
        plainSha256: "84ee37bf133a4cafb62bc39e67e86d1d74e47c42fc4d21b9dc3e1e52c62f0cf4",
        size: 431_312, label: "Mmax2 110P 解速（第三方用户上传）", thirdParty: true
    )

    static let mzmix25Stock = FirmwareAsset(
        fileName: "MZMIX25_stock.bin",
        sha256: "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe",
        plainSha256: "b19d909ef500d7d272cab416402b17e35ec5d7d5ef090615a2608b7a09f04d3d",
        size: 412_736, label: "MZ MIX 25 原厂", thirdParty: false
    )

    static let mzmix25Speed = FirmwareAsset(
        fileName: "MZMIX25_speed.bin",
        sha256: "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc",
        plainSha256: "8555903bba8b23ad061a00b61dc2ebc7bf8b3dfce612384301e90dc0df54ff57",
        size: 412_736, label: "MZ MIX 25 解速（第三方用户上传）", thirdParty: true
    )

    // MARK: F2z 110 MAX（上游 2.7.0 / 2.7.1 新增）

    static let f2zStock = FirmwareAsset(
        fileName: "F2Z_DIS_v865_stock.bin",
        sha256: "67550fb0783ce6d202b0437d656d4a0c5049b34d567785166303061c66bea9d4",
        plainSha256: "d8a27ad1271aaedfb47c444067e1f7ffdb2908563dcdcf2910d74dfd07d4d440",
        size: 412_840, label: "F2z 110 原厂 v865", thirdParty: false
    )

    static let f2zRescue = FirmwareAsset(
        fileName: "F2Z_DIS_v865_rescue.bin",
        sha256: "3737f0a709b95820035c4f44ec458784eaab8545e5068dded0aa653a5baf72c9",
        plainSha256: "93022a4e44d9b66d829f7adb1ea967818c128f5383d782025eed1e368ced1132",
        size: 412_840, label: "F2z 110 救砖固件（MZ2024 兼容层）", thirdParty: false
    )

    static let f2zSpeed = FirmwareAsset(
        fileName: "F2Z_DIS_v865_25.bin",
        sha256: "8ada27246f41818f41cc9333c0eff4798119b578fa7abb0e6c61165f21861672",
        plainSha256: "1ad9711866c4aad296219502d93b525795b14331553236f800bf9a8e0144ff26",
        size: 412_840, label: "F2z 110 显示解速 v865", thirdParty: false
    )

    static let f2zMaxStock = FirmwareAsset(
        fileName: "F2Z_110MAX_DIS_2401_stock.bin",
        sha256: "d75f06bab03a5d5c774066b00f5dfb3878c66dee5dfe8e1d795459dbad4740f2",
        plainSha256: "6ff14030da2ccf35702efbf585b3330e43b0a1551bc883d290812becc46f3100",
        size: 423_320, label: "F2z 110 Max 原厂 v2401", thirdParty: false
    )

    static let f2zMaxSpeed = FirmwareAsset(
        fileName: "F2Z_110MAX_DIS_2401_speed.bin",
        sha256: "30f8b20f906e0fbe3b8988970099cb7aa4873ebe4c53358f57671ee8e0fb37e0",
        plainSha256: "b2fc3710b887931b9ac720dfdb65e2bd632274091d37075c2fd516387d8eeac6",
        size: 423_320, label: "F2z 110 Max 显示解速 v2401", thirdParty: false
    )

    static let f2zTft = FirmwareAsset(
        fileName: "F2Z_110MAX_TFT_v342.bin",
        sha256: "65973f1858607d63f0a0f2e98580fcb1f835e1afc5280c5bcfcae788775acfc1",
        plainSha256: "aeed14e8a5998e77172d3b05488f020f56676773a2c6e0fb3b38f7d097bef761",
        size: 1_791_552, label: "F2z 110 TFT v342（临时固件）", thirdParty: false
    )

    // MARK: TFT

    static let tftStock = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin",
        sha256: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa",
        plainSha256: "eb809308aa043a356abac550c10ca100f64c8b3a29fe4d31fd1ba040aa735abf",
        size: 1_791_280, label: "TFT 原厂 Z019CYX25E8C8297 v341", thirdParty: false
    )

    // MARK: - 选择

    static func stock(for profile: FirmwareProfile) -> FirmwareAsset {
        switch profile {
        case .mzmix2024: return disStock
        case .mz3_30: return mz3Original
        case .fz330: return fz330Stock
        case .cz90: return cz90Stock
        case .fz3_110: return fz3Stock
        case .mmax110mk2: return mmax110Mk2Stock
        case .mzmax2025: return mzmix25Stock
        case .nzmix: return nzmixStock
        case .f90m: return f90mStock
        case .vzmix: return vzmixStock
        case .mz1_30: return mz1Stock
        case .mmax2: return mmax2Stock
        case .mzmix25: return mzmix25Stock
        case .f2z110: return f2zStock
        case .f2z110max: return f2zMaxStock
        }
    }

    static func speed(for profile: FirmwareProfile) -> FirmwareAsset {
        switch profile {
        case .mzmix2024: return disSpeed
        case .mz3_30: return mz3Speed
        case .fz330: return fz330Speed
        case .cz90: return cz90Speed
        case .fz3_110: return fz3Speed
        case .mmax110mk2: return mmax110Mk2Stock
        case .mzmax2025: return mzmax2025Candidate
        case .nzmix: return nzmixDisplay
        case .f90m: return f90mSpeed
        case .vzmix: return vzmixSpeed
        case .mz1_30: return mz1Speed
        case .mmax2: return mmax2Speed
        case .mzmix25: return mzmix25Speed
        case .f2z110: return f2zSpeed
        case .f2z110max: return f2zMaxSpeed
        }
    }


    static func tft(for profile: FirmwareProfile) -> FirmwareAsset? {
        if profile == .f2z110 { return f2zTft }
        if profile == .mz3_30 || profile == .fz330 || profile == .mzmax2025 || profile == .fz3_110 { return mz3TftStock }
        return profile.isMzMix ? tftStock : nil
    }



    /// 只有 F2z 有救砖包：用 MZ2024 引导头包住 F2Z v865 载荷，
    /// 给那些被原厂 MZ2024 DIS 引导层拒绝 raw F2ZVCU 的车用。
    /// 某个方案下所有可写入的固件（按文件名去重；F90M 这类 stock==speed 的不会重复）
    static func all(for profile: FirmwareProfile) -> [FirmwareAsset] {
        var result: [FirmwareAsset] = []
        var seen = Set<String>()
        let candidates: [FirmwareAsset?] = [
            profile.hasStock ? stock(for: profile) : nil,
            profile.hasSpeed ? speed(for: profile) : nil,
            rescue(for: profile),
            tft(for: profile),
            profile == .nzmix ? nzmixBoost : nil,
        ]
        for asset in candidates.compactMap({ $0 }) {
            if seen.insert(asset.fileName).inserted { result.append(asset) }
        }
        return result
    }

    static func rescue(for profile: FirmwareProfile) -> FirmwareAsset? {
        profile == .f2z110 ? f2zRescue : nil
    }

    // MARK: - 读取与校验

    static func load(_ asset: FirmwareAsset) throws -> Data {
        if asset.passthrough {
            guard let raw = readBundled(asset.fileName) else {
                throw BLEError.message("内置固件缺失：\(asset.fileName)")
            }
            guard sha256Hex(raw) == asset.sha256 else {
                throw BLEError.message("固件 SHA-256 校验失败，已阻止写入")
            }
            return raw
        }
        guard let plain = readBundled(asset.plainFileName) else {
            throw BLEError.message("内置固件缺失：\(asset.plainFileName)")
        }
        guard plain.count == asset.size - 4 else {
            throw BLEError.message("固件大小不符（\(plain.count + 4) ≠ \(asset.size)），已阻止写入")
        }
        guard sha256Hex(plain) == asset.plainSha256 else {
            throw BLEError.message("明文固件 SHA-256 校验失败，已阻止写入")
        }
        let encrypted = NinebotTEA().encrypt(plain)
        guard encrypted.count == asset.size, sha256Hex(encrypted) == asset.sha256 else {
            throw BLEError.message("重新加密结果与原厂包不一致，已阻止写入")
        }
        return encrypted
    }

    static func readBundled(_ fileName: String) -> Data? {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        let candidates: [URL?] = [
            Bundle.main.url(forResource: fileName, withExtension: nil, subdirectory: "Firmware"),
            Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Firmware"),
            Bundle.main.url(forResource: fileName, withExtension: nil),
            Bundle.main.url(forResource: base, withExtension: ext),
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        // 未直接打包的派生固件：按 delta 补丁从 base 重建
        if let rebuilt = FirmwareDeltas.rebuild(fileName) { return rebuilt }
        return nil
    }

    static func loadExternal(url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw BLEError.message("固件文件为空") }
        guard data.count % 8 == 0 else {
            throw BLEError.message("固件大小必须是 8 的倍数（当前 \(data.count) 字节）")
        }
        return data
    }
}
