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

    var id: String { rawValue }

    var isMzMix: Bool { self == .mzmix2024 }
    /// 2.7.9 起：TFT v342 属于 F2z 110；F2z 110 Max 没有 TFT，也没有救砖包。
    var hasTFT: Bool { isMzMix || self == .f2z110 || self == .mz3_30 || self == .fz330 || self == .mzmax2025 || self == .fz3_110 }
    var hasRescue: Bool { self == .f2z110 }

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
        }
    }

    var isThirdPartySpeed: Bool {
        self == .mmax2 || self == .mzmix25 || self == .nzmix || self == .f90m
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
    var shortName: String { fileName.replacingOccurrences(of: "_blueEncrypt.bin", with: "") }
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

    /// 测试分支专用（test）：v14 灯效底座 + 25 km/h 显示永久解锁（默认解锁、App 可关、重启恢复）
    /// + 功率爆闪改为固定 5700W 基准（阈值 90% ≈ 5130W）+ 默认色紫 #992ABD / 黄 #FEFA41
    /// + 默认阈值 90% 且默认开启。
    static let lightingV5 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_v14_unlock25_v5.bin",
        sha256: "6282736f715bd5a2028e4f1e9a11b3ee30831a8a4e4483b4991d70c1ef0b51da",
        plainSha256: "1f981ea69d4e37cbb04d43bed87e67357bd9b9c12418c168a57f7da095efe0af",
        size: 392_968, label: "灯效+解锁+爆闪 v5（测试）", thirdParty: false
    )

    /// 独立灯效固件 v14：仅用于 MZMIX2024 的 DIS v601，刷完才有 F2/F3 的灯光设置。
    static let lightingFirmware = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_Settings_blueEncrypt.bin",
        sha256: "17aa57aea3f6c1460d5287d249ea969ec3fc9bc8e2cbdb861e5659959077669a",
        plainSha256: "d62ea68701a012125b6f03f5edaeef170e57e79bd8ccb4d0f8e75f983c165432",
        size: 392968, label: "灯效固件 v14（DIS v601）", thirdParty: false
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

    /// MZ MIX 2024 TFT 电压/电流/功率面板包
    static let mzMixPowerPanelV17 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_power_panel_v17_blueEncrypt.bin",
        sha256: "5d0d1864988425474c3e712601915f7e7b07e0c43cdfce8267c58a31862a8310",
        plainSha256: "acd6cd037105637813da265bb7758cce4a4d38ca035280ce882a6b2faab1a3c3",
        size: 1796400, label: "TFT 功率面板 v17", thirdParty: false
    )

    /// MZ MIX 2024 TFT 功率面板 + 氮气卡片（v38：接管 boosting / status / percentage 三个信号）
    static let mzMixNosV38 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_power_panel_nos_v38_blueEncrypt.bin",
        sha256: "073f24ea19d8c6f280a30e3e7e732d75f351ab3798d793ee781de2717d909ac1",
        plainSha256: "994f3f5c032d416cc2d532721591e9f1df603c0114678a9e1131b208e4ed68cb",
        size: 1796400, label: "TFT 功率面板 + 氮气卡片 v38", thirdParty: false
    )

    /// 与 v38 同一跳板的空洞探针（v39）：绕道但原样返回，106 个信号零差异，
    /// 用来单独验证「劫持信号读取路径」本身是否被固件接受，不产生任何功能变化。
    static let mzMixNosV39Probe = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_probe_v39_blueEncrypt.bin",
        sha256: "6913cd883fb20da51bfabe4ada713f5e8e0bb317d0959a49133399a8de40332e",
        plainSha256: "4147b13ab01f9cc1de55101b97913c1d5ba5b767b34cdd0c294962c2195ee113",
        size: 1796400, label: "TFT 氮气探针 v39（不改任何信号）", thirdParty: false
    )

    /// v42：在 v38 基础上把「进入」与「保持」拆开。
    /// 进入仍需连续 3 帧 > 5200W（滤掉起步/上坡的单帧冲高，避免日常误吞），
    /// 进入后只要 > 5000W 就继续消耗（抵消大电流下的电压 sag，稳态 5.1kW 也能一路掉）。
    static let mzMixNosV42 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_v42_blueEncrypt.bin",
        sha256: "5eb6232aca6d85097ca2890ca7f2ecf883179e10ed4c17ffcebc891801eeb36f",
        plainSha256: "33c70b277d7251335a23c2fcdfd5dc3193951531bb192391ab939fba18cc4e37",
        size: 1796400, label: "TFT 氮气卡片 v42（迟滞版）", thirdParty: false
    )

    /// v43：回到 v38 的单帧进入（不设连续帧门槛），只把「保持」线从 5200W 降到 5000W。
    /// v42 的连续 3 帧判定会把真机上真实氮气的短峰值一并滤掉，导致完全不动；
    /// 单帧进入 + 5000W 保持的组合下，日常单帧瞬冲最多只损失一格并回满，不会连续吞气。
    static let mzMixNosV43 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_v43_blueEncrypt.bin",
        sha256: "86ba1c7869026461cc0299c662daf8ab2861cf034d4446b9f26d62f383b001dd",
        plainSha256: "4ec5b16d986746df0169b514790c48cefb260df6b62666e8feca2e02024ac856",
        size: 1796400, label: "TFT 氮气卡片 v43（单帧进入）", thirdParty: false
    )

    /// v44：时间驱动。触发一次后按 RTOS tick 无条件跑完，不再逐帧看功率。
    static let mzMixNosV44 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_v44_blueEncrypt.bin",
        sha256: "3c4cb09d9de75de8bdbd34896da7b3cb00e1b675e364002468c08aa80a4fc1fd",
        plainSha256: "d4e8626e1b8023886a1b55ec2065986cb8ecdb19e96cced13c2d8aa8477bd768",
        size: 1796400, label: "TFT 氮气卡片 v44（时间驱动）", thirdParty: false
    )

    /// v45：修正 v38–v44 的致命存储错误。进度此前存在 [0x16]（nitrogen_boosting 槽位），
    /// 而数据同步层每帧都会按 offset 直接覆盖它，导致算出的进度刚显示一格就被写回，
    /// 表现为「跳 1-2 像素后回弹」。本版把 pct/phase/时间戳搬到 0x46/0x47/0x48/0x49
    /// （boot_animation_mode 等仪表本地配置槽位，控制器从不上报，全镜像无代码读取）。
    static let mzMixNosV45 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_v45_blueEncrypt.bin",
        sha256: "0111aafb98cf40f7b06559f201c65a1067eef5d6ca23628df650258f76c2309a",
        plainSha256: "a55a8c8f6031c627cbaed3f880c9875e880ebb9c52b14cca90fa77333519b6b3",
        size: 1796400, label: "TFT 氮气卡片 v45（存储修正）", thirdParty: false
    )

    /// v47：按控制器的真实计时模型重写。控制器自己是「消耗时长 : 充能时长 = 1 : 3」的固定比例，
    /// 所以仪表只要记两个数：氮气启动时刻、消耗了多久（d），每次刷新用 (now-start-d) 现算充能进度。
    /// 推导：回充时 pct = 100 - 2(3d-e)/9，e 是停止后经过的 tick，d 被约掉，不需要额外存。
    /// 松开油门即刻停止消耗并转入充能，充能总时长 = 3d，用多少充多少，不做满 15 秒的硬计时。
    static let mzMixNosV47 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_nos_v47_blueEncrypt.bin",
        sha256: "ecd4b2b6f89b034e61ea8c33946908dc90c995f538788e41004e1913e9433756",
        plainSha256: "18f0cb18a3904ac43f5d1da4f6b68de4c692a1acb39d74f76dceb952063d37c3",
        size: 1796400, label: "TFT 氮气卡片 v47（比例充能）", thirdParty: false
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

    /// MZ3 30 的 TFT 彩蛋版（上游 2.8.2 新增）
    static func extraTFT(for profile: FirmwareProfile) -> FirmwareAsset? {
        profile == .mz3_30 ? mz3TftEgg : nil
    }

    static func speedToggle(for profile: FirmwareProfile) -> FirmwareAsset? {
        profile == .mz3_30 ? mz3SpeedToggle : nil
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
