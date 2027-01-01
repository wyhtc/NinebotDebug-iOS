import Foundation
import zlib

enum FirmwareProfile: String, CaseIterable, Identifiable {
    case mzmix2024 = "MZMIX2024"
    case untested = "未测试固件"
    case mzmax2025 = "MZMAX2025"
    case mz3_30 = "MZ3 30"
    case fz3_110 = "Fz3 110"
    case fz330 = "FZ330"
    case cz90 = "Cz90"
    case mmax2 = "Mmax2 110P"
    case mmax110mk2 = "MMAX110 Mk2"
    case mzmix25 = "MZ MIX 25"
    case f2z110 = "F2z 110"
    case f2z110max = "F2z 110 Max"
    case nzmix = "NZMIX"
    case f90m = "F90M / Fz110 / 老款 FZMix"
    case vzmix = "VZ MIX"
    case mz1_30 = "MZ1 30"

    var id: String { rawValue }

    static func restoring(_ saved: String) -> FirmwareProfile? {
        saved == "F90M / 老款 FZMix" ? .f90m : FirmwareProfile(rawValue: saved)
    }

    var isMzMix: Bool { self == .mzmix2024 || self == .untested }
    var hasVoltageOptions: Bool { isMzMix }
    var hasTFT: Bool { FirmwareCatalog.tft(for: self) != nil }
    var hasRescue: Bool { self == .f2z110 }

    var subtitle: String {
        switch self {
        case .mzmix2024: return "原电压源 0xB1"
        case .untested: return "修正电压源 0x33"
        case .mzmax2025: return "MZMAX2025 DIS v3.1.5"
        case .mz3_30: return "Mz3 30 v2.37.8412"
        case .fz3_110: return "Fz3 110 DIS v14.1.11"
        case .fz330: return "FZ330 DIS 61358"
        case .cz90: return "Cz90 DIS v1323"
        case .mmax2: return "Mmax2 110P v6.4.1"
        case .mmax110mk2: return "2VDA · DIS 原厂恢复"
        case .mzmix25: return "MZ MIX 25 v3.1.5"
        case .f2z110: return "F2z 110 v865"
        case .f2z110max: return "F2z 110 Max v2401"
        case .nzmix: return "NZMIX DIS V1.3.14"
        case .f90m: return "\(rawValue) DIS v2.5.11"
        case .vzmix: return "VZ MIX DIS v3.2.7"
        case .mz1_30: return "MZ1 30 DIS v2.0.4"
        }
    }

    var disWriteTitle: String {
        switch self {
        case .mzmax2025: return "写入 DIS 候选显示固件"
        case .nzmix: return "写入 DIS 显示固件 V1.3.14"
        case .f90m: return "写入 DIS 速度固件 v2.5.11"
        case .vzmix: return "写入 DIS 解速固件 v3.2.7"
        case .mz1_30: return "写入 DIS 解速 + KW 固件 v2.0.4"
        default: return "写入显示解锁"
        }
    }

    var manualFirmwareWriteNote: String? {
        switch self {
        case .mzmax2025:
            return "需手动确认实车为 MZMAX2025。序列号前缀 2PDA 也用于 MMAX2 110P。原厂 DIS v3.1.5 与 TFT v607 为上游核对的共用载荷。候选 DIS 只调整了部分阈值，实车表现待验证。"
        case .mmax110mk2:
            return "用户提供的原厂 DIS 包。请核对实车为 MMAX110 Mk2（2VDA），实车写入待验证。"
        case .nzmix:
            return "NZMIX 原厂包、Zeus 显示固件和第三方紫色爆闪固件均由用户提供。请核对 DIS 型号与版本，实车兼容性待验证。"
        case .f90m:
            return "原厂包和第三方速度固件均为 DIS v2.5.11，采用 128 字节标准分包。尚未验证 FZ110 的实车兼容性，请核对仪表板型号和固件版本。"
        case .vzmix, .mz1_30:
            return "\(subtitle) 的原厂恢复包和修改包均由第三方用户上传。请手动核对车型、仪表板型号和版本，实车兼容性待验证。"
        default:
            return nil
        }
    }
}

struct CustomFirmware {
    let name: String
    let data: Data
    let sha256: String
    let knownLabel: String?
    let containerChecked: Bool
    var f2zLighting: F2ZLightingConfig? = nil
    var isV341Theme = false
    var indexedMarket: FirmwareAsset? = nil

    var isF2ZLighting: Bool {
        f2zLighting != nil || sha256 == F2ZLightingGenerator.defaultHash ||
        sha256 == F2ZLightingGenerator.baseHash || F2ZLightingGenerator.looksLikePackage(name)
    }

    var size: Int { data.count }

    var containerStatus: String {
        containerChecked ? "容器校验和通过" : "文件长度未按 8 字节对齐，无法校验容器。文件可能不完整，请先核对来源和哈希。"
    }

    var isMzMixGearPair: Bool {
        FirmwareCatalog.mzMixPairInfo(sha256: sha256) != nil
    }

    var isMzMixTheme: Bool {
        isV341Theme || FirmwareCatalog.mzMixThemes.contains { $0.sha256 == sha256 }
    }

    var isMMAX2TftStock: Bool {
        sha256 == FirmwareCatalog.mmax2TftStock.sha256
    }

    var isMMAX2TftCardToggle262: Bool {
        sha256 == FirmwareCatalog.mmax2TftCardToggle262.sha256
    }

    var market8Asset: FirmwareAsset? {
        indexedMarket ?? FirmwareCatalog.market8Assets.first { $0.sha256 == sha256 }
    }

    var isMMAX2Tft262: Bool {
        isMMAX2TftStock || isMMAX2TftCardToggle262 || market8Asset?.tftVersion == "2.6.2"
    }

    var isMMAX2Reference: Bool {
        sha256 == FirmwareCatalog.mmax2TftReference.sha256 || sha256 == FirmwareCatalog.mmax2TftCardToggle.sha256
            || market8Asset?.tftVersion == "2.5.17"
    }
}

struct FirmwareAsset {
    enum Storage: Equatable {
        case plainDIS(sha256: String)
        case encryptedTFT
        case verificationOnly
    }

    let fileName: String
    /// 原始 BIN 的 SHA-256，所有可写固件都必须与此匹配。
    let sha256: String
    let storage: Storage
    let size: Int
    let label: String
    let thirdParty: Bool
    // The instrument's base version, independent of a theme's own revision.
    var tftVersion: String? = nil

    var bundledFileName: String {
        switch storage {
        case .plainDIS: return fileName.replacingOccurrences(of: ".bin", with: ".fw")
        case .encryptedTFT, .verificationOnly: return fileName
        }
    }

    var shortName: String { fileName.replacingOccurrences(of: "_blueEncrypt.bin", with: "") }

    func labeled(_ label: String) -> FirmwareAsset {
        FirmwareAsset(fileName: fileName, sha256: sha256, storage: storage,
                      size: size, label: label, thirdParty: thirdParty, tftVersion: tftVersion)
    }
}

struct TFTVersionGroup: Identifiable {
    let version: String
    let assets: [FirmwareAsset]
    var id: String { version }
}

enum FirmwareCatalog {
    // MARK: DIS

    static let disStock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin",
        sha256: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5",
        storage: .plainDIS(sha256: "d33ab53e4343065c5214abf21a8ba7319beacf0eb8dba7a7cc732280bf66ffdd"),
        size: 385_024, label: "DIS 原厂 MZMIX2024", thirdParty: false
    )

    static let disSpeed = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_speed.bin",
        sha256: "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973",
        storage: .plainDIS(sha256: "6864c13fe5e253f295b98e1db874fe0aff40a6f3b6c40a45636c937f0d159e66"),
        size: 385_024, label: "DIS 显示解锁（仅速度显示）", thirdParty: false
    )

    static let disVoltageV1Stock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_time_voltage_v1_blueEncrypt.bin",
        sha256: "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a",
        storage: .plainDIS(sha256: "9aa341a9da2ad982af97ee574d219bfd71d76d89e498016ea288f3c3dbe82025"),
        size: 385_024, label: "DIS 原厂 + 时间电压 V1 (0xB1)", thirdParty: false
    )

    static let disVoltageV1Unlock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v1_blueEncrypt.bin",
        sha256: "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260",
        storage: .plainDIS(sha256: "6a6cc8a852b7959f9f6ada828641afa406365bf18e94f5efa198638ed70abbeb"),
        size: 385_024, label: "DIS 显示解锁 + 时间电压 V1 (0xB1)", thirdParty: false
    )

    static let disVoltageV2Stock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_time_voltage_v2_index33_blueEncrypt.bin",
        sha256: "9374be930b5c176270a3c2e0001a9fbfe8b1ac5095c890a1db170822beaf23e5",
        storage: .plainDIS(sha256: "694c07c14b518a4bf36f9e720b4e91ba0ca3ee85608e534bb99d08851180c1a1"),
        size: 385_024, label: "DIS 原厂 + 时间电压 V2 (0x33)", thirdParty: false
    )

    static let disVoltageV2Unlock = FirmwareAsset(
        fileName: "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v2_index33_blueEncrypt.bin",
        sha256: "eefcb3c7a4a13f295e041a79b0ff09ac0cc434e37a0f8db7102446c5ae1c74dc",
        storage: .plainDIS(sha256: "8a7cc4de8352f989c5a84067be8aa65d5ee87bb904350d085289289fac5c1ac0"),
        size: 385_024, label: "DIS 显示解锁 + 时间电压 V2 (0x33)", thirdParty: false
    )

    // MARK: Fz3 110

    static let fz3Stock = FirmwareAsset(
        fileName: "FZ3_110_DIS_v14_1_11_stock.bin",
        sha256: "6517df9504977b51fd071415f57978ce337fef766abdae7f0cdf4d25277c25d4",
        storage: .plainDIS(sha256: "131f5cce21b0cf330973b3591dd7ba081b5251005dc14740da11cc26e959cf99"),
        size: 412_776, label: "Fz3 110 DIS v14.1.11 原厂", thirdParty: false
    )

    static let fz3Speed = FirmwareAsset(
        fileName: "FZ3_110_DIS_v14_1_11_speed.bin",
        sha256: "50e9ca9994b63bfc79838fe1b64b61970be5cf5f5dddf9264849f0616ccc720e",
        storage: .plainDIS(sha256: "f23a2657d01507dff7bdd0f3660e49ecb2534f785e85df8791a1c0cf54cbcab6"),
        size: 412_776, label: "Fz3 110 DIS v14.1.11 显示解锁（第三方用户上传）", thirdParty: true
    )

    // MARK: FZ330（上游 2.8.0）

    static let fz330Stock = FirmwareAsset(
        fileName: "FZ330_DIS_61358_stock.bin",
        sha256: "87b9c481a582a1d8f7ee98728470778fda569b98ef75d44415e075ffdbc2d86d",
        storage: .plainDIS(sha256: "1f17d6fc5908736683c5d0068b44f0d1ce10156c7677d5d536a005b82aa265c6"),
        size: 404_728, label: "FZ330 原厂 61358", thirdParty: false
    )

    static let fz330Speed = FirmwareAsset(
        fileName: "FZ330_DIS_61358_speed_v4.bin",
        sha256: "911364703f9833233b3b25f21ce02428cae53942d85f029fe1f1bcb85bf0f7f0",
        storage: .plainDIS(sha256: "8e9ace1113f162046eda364522d64073965e8f18ae2acbc5de0815a2a5d2c99a"),
        size: 404_728, label: "FZ330 显示解速 v4", thirdParty: false
    )

    /// 独立灯效固件 v7：仅用于 MZMIX2024 的 DIS v601，刷完才有 F2/F3 的灯光设置。
    static let lightingFirmware = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v7_blueEncrypt.bin",
        sha256: "86c6906a5bc358d158902eb5a68ec6f907bdede15a8ec4c1679dd892b9a1691f",
        storage: .plainDIS(sha256: "81e03e9b76b450aca98332487971b1fbbe967068733ca205c37f2c83b52cef6d"),
        size: 392_968, label: "灯效固件 v7（DIS v601）", thirdParty: false
    )

    static let lightingFirmwareV12 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v12_DisplayFix_blueEncrypt.bin",
        sha256: "7478532c51c43a8bd57964f1f51de03bf58fbbbdc72ef06936a63b15ad061f46",
        storage: .plainDIS(sha256: "bcf17f01b4c358dc43338be73cfe547eed39fd848e0c647c249814d8b67435a0"),
        size: 392_968, label: "灯效固件 v12（DIS v601）", thirdParty: false
    )

    static let lightingFirmwareV13 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v13_SingleColorFix_blueEncrypt.bin",
        sha256: "58ff2b11bd4efca6be15529f1f828cbf10e952f47a1343f65156444c5ab32dbb",
        storage: .plainDIS(sha256: "d074cb3192c1d98aea45c4d182c9c1fb7dce80088afa53cadecc75d80f6010e5"),
        size: 392_968, label: "灯效固件 v13（DIS v601）", thirdParty: false
    )

    static let lightingFirmwareV14 = FirmwareAsset(
        fileName: "DIS_v601_v14_TFT_R5_gear_bridge_blueEncrypt.bin",
        sha256: "d1d5a17734b53d4a38e77e3d46d79dac049e7cc15a127676b6bbc0bbe0b7725a",
        storage: .plainDIS(sha256: "874328cd574cbef992244e2d1a88d8ef363812add7b1b22e0dac4c73216a0646"),
        size: 393_224, label: "DIS v14 TFT R5 档位联动版（DIS v601）", thirdParty: false
    )

    static let mzMixPowerPanel = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_practical_v20_2_gear_bridge_blueEncrypt.bin",
        sha256: "e3f5cb65efc22223859f8566849176151cc1e02caa570a92d02c31d95482faa2",
        storage: .encryptedTFT,
        size: 1_841_544, label: "TFT v20.2 档位联动版（TFT v341，配套 DIS v14 TFT R5）", thirdParty: false,
        tftVersion: "341"
    )

    /// 自有魔改 v5：v14 灯效底座上做 25km/h 解锁持久化，配套 TFT v17 功率面板。
    static let lightingMagicV5 = FirmwareAsset(
        fileName: "DIS_v601_v4_Lighting_BLE_v14_unlock25_v5_blueEncrypt.bin",
        sha256: "6282736f715bd5a2028e4f1e9a11b3ee30831a8a4e4483b4991d70c1ef0b51da",
        storage: .plainDIS(sha256: "1f981ea69d4e37cbb04d43bed87e67357bd9b9c12418c168a57f7da095efe0af"),
        size: 392_968, label: "魔改 v5 · 灯效 v14 解锁 25（配 TFT v17）", thirdParty: false
    )

    /// 自有 TFT v17：左侧状态卡（电压/电流/功率/速度条），配套魔改 v5。
    static let mzMixPowerPanelV17 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_power_panel_v17_blueEncrypt.bin",
        sha256: "5d0d1864988425474c3e712601915f7e7b07e0c43cdfce8267c58a31862a8310",
        storage: .encryptedTFT,
        size: 1_796_400, label: "TFT v341 功率面板 v17（配魔改 v5）", thirdParty: false,
        tftVersion: "341"
    )

    // A previous revision is no longer listed in the live catalog. Keep its
    // board and model restrictions when a rider reimports a saved BIN.
    static func isGearBridgeTFT(sha256: String) -> Bool {
        sha256 == mzMixPowerPanel.sha256 ||
            sha256 == "37317a598933df9988132a7b7dee5d8a2dc9ed7795d104299125896fea8d5afe"
    }

    fileprivate static func mzMixPairInfo(sha256: String) -> (isTFT: Bool, label: String)? {
        if isGearBridgeTFT(sha256: sha256) { return (true, mzMixPowerPanel.label) }
        if sha256 == lightingFirmwareV14.sha256 { return (false, lightingFirmwareV14.label) }
        switch sha256 {
        case "77c36de59ecd2dcea6e660bf70fddbd4611982922536879fa5ba96feeff4fd5c":
            return (false, "DIS 菜单配套固件 v14 TFT R4（DIS v601）")
        case "3fe2124b494fe8e9a001c9b6fc512995f04c1e97057f73c4704e0db46cd1bed0":
            return (true, "TFT v341 实用版 v19.4（配套 DIS v14 TFT R4）")
        default: return nil
        }
    }

    static let mzMixTftEva01 = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_Unit02_EVA01_Menu18_NOS_blueEncrypt.bin",
        sha256: "f533358101a5267ece968f1ad98ca692d1dcfdbcbb4fed964178d04970eaba73",
        storage: .encryptedTFT,
        size: 1_804_592, label: "TFT 初号机 · 二级菜单 18（第三方用户上传）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftEva02 = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_Unit02_EVA02_R4_NOS50_BLE_200ms_blueEncrypt.bin",
        sha256: "40262ea012c9e420b7fd2ade86d8d2bcfa96ec28655f7a883ab11e6152a513d1",
        storage: .encryptedTFT,
        size: 1_813_736, label: "TFT 明日香 R4（含菜单，第三方用户上传）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftChiren = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_Unit02_EVA02_R4_NOS50_BLE_200ms_Chiren_blueEncrypt.bin",
        sha256: "f261703b9b1049f93e38f4b1e896b4f7c94a819958dea03bf25c6ad277ddddc6",
        storage: .encryptedTFT,
        size: 1_813_736, label: "TFT 赤刃（含菜单，第三方用户上传）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixThemes = [mzMixTftEva01, mzMixTftEva02, mzMixTftChiren]

    /// 2026-12 从公开仓库收集的 MzMix 半彩屏 TFT 包，全部为第三方发布。
    static let mzMixTftRglyphV5 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_NINEBOT_R_GLYPH_v5.bin",
        sha256: "9e15e68df44427bcbac4809db9339f43d227efeb62c49dc7d4f3e42fbc941971",
        storage: .encryptedTFT,
        size: 1_791_280, label: "TFT 白色 Ninebot 字形 v5 累积版（第三方，实测可刷）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftPowerMenu18 = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_power_menu_v18_1_xyll.bin",
        sha256: "dc51869e4226203d70a3208813df5056e4be0446ae10613c0de90496fffd5802",
        storage: .encryptedTFT,
        size: 1_804_592, label: "TFT 二级菜单 power_menu v18.1（第三方 xyll 包）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftAsuka = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_asuka_blueEncrypt.bin",
        sha256: "91d9f4cef46c3246a33abc928fa216ea31aea10d87e12c52f2622406a78e14f2",
        storage: .encryptedTFT,
        size: 1_791_280, label: "TFT 明日香主题 · 简洁版（第三方用户上传）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftSilver = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_silver_blueEncrypt.bin",
        sha256: "642f1beeb7fa39167a7c68aff5cc60a694a035d7cda95498f1da46306c9f0adc",
        storage: .encryptedTFT,
        size: 1_791_280, label: "TFT 银灰主题（第三方用户上传）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixTftHalfMenu = FirmwareAsset(
        fileName: "TFT_MZMIX24_v341_half_menu_emoto.bin",
        sha256: "458e0219dda675882e5c284d1653c20a7a49e0b0cc2cf3d6ede12e15433097b5",
        storage: .encryptedTFT,
        size: 1_804_592, label: "TFT 半彩屏菜单包（第三方，标称电摩慎刷）", thirdParty: true,
        tftVersion: "341"
    )

    static let mzMixCollectedTfts = [mzMixTftRglyphV5, mzMixTftPowerMenu18, mzMixTftAsuka,
                                     mzMixTftSilver, mzMixTftHalfMenu]
    static let mzMixThemeWarning = "第三方主题仅适用于 MZMIX2024（0WDA）的 TFT v341。请先核对屏幕型号和固件版本。未经过实车验证，写错可能导致仪表无法启动。"

    // MARK: 其它车型

    static let vzmixStock = FirmwareAsset(
        fileName: "VZMIX_DIS_v3_2_7_stock.bin",
        sha256: "c6fec3c61b19a26b4b8e0c13e858a9d1d9ef21780ac816309944a8869b08734c",
        storage: .plainDIS(sha256: "56dd6c62915eed07c48b383f52828cd0fd08e08f1f0f685c915030119f0f7c21"),
        size: 99_888, label: "VZ MIX DIS v3.2.7 原厂（第三方用户上传）", thirdParty: true
    )

    static let vzmixSpeed = FirmwareAsset(
        fileName: "VZMIX_DIS_v3_2_7_speed.bin",
        sha256: "99d1da481d9b840d6dc93832f6f8b0e861500fe8c97161cdbf709e387fe23e62",
        storage: .plainDIS(sha256: "0a1b2aef6f24b754146feed166e5f90370ae55e8e5b7c3c21f65821f90f3d03e"),
        size: 99_888, label: "VZ MIX DIS v3.2.7 解速（第三方用户上传）", thirdParty: true
    )

    static let mz1Stock = FirmwareAsset(
        fileName: "MZ1_30_DIS_v2_0_4_stock.bin",
        sha256: "01f9ae9a0d97ad2ec249cd91a7e3d6f72966a82d85221165a961a26fa35de80b",
        storage: .plainDIS(sha256: "f834fb5624927b3e6ae8706d778dd9c277c29c097834a53d31f98f5e672e43ba"),
        size: 367_104, label: "MZ1 30 DIS v2.0.4 原厂（第三方用户上传）", thirdParty: true
    )

    static let mz1Speed = FirmwareAsset(
        fileName: "MZ1_30_DIS_v2_0_4_speed_kw.bin",
        sha256: "af40988b50df9ca53ca9f7d3587661e673ca4394d25ab6a44b678f5dbd1028d5",
        storage: .plainDIS(sha256: "eb8485047b1eb2c1b2c0fb96fc32a0b2b2d30f60e96aeedc968eb95af82f02de"),
        size: 367_104, label: "MZ1 30 DIS v2.0.4 解速 + KW（第三方用户上传）", thirdParty: true
    )

    static let mz3Original = FirmwareAsset(
        fileName: "MZ3_30_original.bin",
        sha256: "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac",
        storage: .plainDIS(sha256: "c1a4db8538d83ac8c0790877ee755da1d52231a932b660aa1c804797c762da49"),
        size: 418_104, label: "MZ3 30 原厂", thirdParty: false
    )

    static let mz3Speed = FirmwareAsset(
        fileName: "MZ3_30_speed.bin",
        sha256: "120cae28f60ea52fcf0f595800867916f84127822aebfc741eb09438649a6d24",
        storage: .plainDIS(sha256: "6175875c531330c77e03b80310c748a0a9d931c76df88285eafd40d242cba039"),
        size: 418_104, label: "MZ3 30 解速（第三方用户上传）", thirdParty: true
    )

    static let mmax2Stock = FirmwareAsset(
        fileName: "MMAX2_110P_stock.bin",
        sha256: "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c",
        storage: .plainDIS(sha256: "3b3ebe33396ea39e0529ac39dc2a2165ddc9dd9dc9528ee0065de59e8d479f1d"),
        size: 431_312, label: "Mmax2 110P 原厂", thirdParty: false
    )

    static let mmax2Speed = FirmwareAsset(
        fileName: "MMAX2_110P_speed.bin",
        sha256: "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641",
        storage: .plainDIS(sha256: "84ee37bf133a4cafb62bc39e67e86d1d74e47c42fc4d21b9dc3e1e52c62f0cf4"),
        size: 431_312, label: "Mmax2 110P 解速（第三方用户上传）", thirdParty: true
    )

    static let mzmix25Stock = FirmwareAsset(
        fileName: "MZMIX25_stock.bin",
        sha256: "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe",
        storage: .plainDIS(sha256: "b19d909ef500d7d272cab416402b17e35ec5d7d5ef090615a2608b7a09f04d3d"),
        size: 412_736, label: "MZ MIX 25 原厂", thirdParty: false
    )

    static let mzmix25Speed = FirmwareAsset(
        fileName: "MZMIX25_speed.bin",
        sha256: "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc",
        storage: .plainDIS(sha256: "8555903bba8b23ad061a00b61dc2ebc7bf8b3dfce612384301e90dc0df54ff57"),
        size: 412_736, label: "MZ MIX 25 解速（第三方用户上传）", thirdParty: true
    )

    // MARK: - 手选车型（Android 上游 2.8.2–2.8.4）

    static let mzmax2025Candidate = FirmwareAsset(
        fileName: "MZMAX2025_DIS_candidate.bin",
        sha256: "1193810dc6e84fab9ebcdbff7bb91c771389c7f80ccad8a0d03e89953274480b",
        storage: .plainDIS(sha256: "bc0aba8c5ac95298f8a19a9a6e8260a5809fc19df367591b0bfee8c60cbbee89"),
        size: 412_736, label: "MZMAX2025 DIS v3.1.5 候选显示固件（第三方用户上传，拾贰提供，未实车验证）", thirdParty: true
    )

    static let nzmixStock = FirmwareAsset(
        fileName: "NZMIX_DIS_v314_stock.bin",
        sha256: "3ac421aebd2fadc6026a8daa559b51108f7b76c91d9940c55c7da5866c98d380",
        storage: .plainDIS(sha256: "ee60df47c1985ae3d30fab42881c43b378d1c4472060e0b5db9b44b0ff2f3b44"),
        size: 102_408, label: "NZMIX DIS V1.3.14 原厂（用户提供）", thirdParty: true
    )

    static let nzmixDisplay = FirmwareAsset(
        fileName: "NZMIX_DIS_v314_displayv4.bin",
        sha256: "d074a84e0ce663bb2f620964222ac7c4d69b177df6d53a136374b70f42503d67",
        storage: .plainDIS(sha256: "9fcc92dbf17f647a59ad0ef94f72695950831e8bee81d01b11025caf1effc063"),
        size: 102_408, label: "NZMIX DIS V1.3.14 显示解锁 displayv4（第三方用户上传，Zeus 提供，未实车验证）", thirdParty: true
    )

    static let nzmixPurpleStrobe = FirmwareAsset(
        fileName: "NZMIX_DIS_ThirdParty_PurpleStrobe.bin",
        sha256: "6066979f355701cf663248c2269c828cb62013d2e1369154fe588c48b19c8747",
        storage: .plainDIS(sha256: "6bfe5dcad2229a80b14159939e8dcdef51fa229c2e15ca7fdd6d604913dea7db"),
        size: 102_408, label: "NZMIX 加速紫色爆闪解25（第三方用户上传）", thirdParty: true
    )

    static let f90mStock = FirmwareAsset(
        fileName: "F90M_DIS_v2_5_11_stock.bin",
        sha256: "f81b55eac73154d1d172dd04fd499adad5d2af99d95bb5639476117db5721e17",
        storage: .plainDIS(sha256: "197f56f701a15fd242031e18b0c829b640e6e97f484a795bcb25d4d8fe6cf667"),
        size: 103_688, label: "\(FirmwareProfile.f90m.subtitle) 原厂（用户提供）", thirdParty: false
    )

    static let f90mSpeed = FirmwareAsset(
        fileName: "F90M_DIS_v2_5_11_speed.bin",
        sha256: "a55c25797249abb41282b1095c1d096d46562d8d8e8e663c3e4d99c56ea9a12c",
        storage: .plainDIS(sha256: "984ff4793011bc3033bc46e4097adf4b61338697dd3dbf376ac476c1743e683c"),
        size: 103_688, label: "\(FirmwareProfile.f90m.subtitle) 速度固件（第三方用户上传，未实车验证）", thirdParty: true
    )

    // MARK: F2z 110 MAX（上游 2.7.0 / 2.7.1 新增）

    static let f2zStock = FirmwareAsset(
        fileName: "F2Z_DIS_v865_stock.bin",
        sha256: "67550fb0783ce6d202b0437d656d4a0c5049b34d567785166303061c66bea9d4",
        storage: .plainDIS(sha256: "d8a27ad1271aaedfb47c444067e1f7ffdb2908563dcdcf2910d74dfd07d4d440"),
        size: 412_840, label: "F2z 110 原厂 v865", thirdParty: false
    )

    static let f2zRescue = FirmwareAsset(
        fileName: "F2Z_DIS_v865_rescue.bin",
        sha256: "3737f0a709b95820035c4f44ec458784eaab8545e5068dded0aa653a5baf72c9",
        storage: .plainDIS(sha256: "93022a4e44d9b66d829f7adb1ea967818c128f5383d782025eed1e368ced1132"),
        size: 412_840, label: "F2z 110 救砖固件（MZ2024 兼容层）", thirdParty: false
    )

    static let f2zSpeed = FirmwareAsset(
        fileName: "F2Z_DIS_v865_25.bin",
        sha256: "8ada27246f41818f41cc9333c0eff4798119b578fa7abb0e6c61165f21861672",
        storage: .plainDIS(sha256: "1ad9711866c4aad296219502d93b525795b14331553236f800bf9a8e0144ff26"),
        size: 412_840, label: "F2z 110 显示解速 v865", thirdParty: false
    )

    static let f2zMaxStock = FirmwareAsset(
        fileName: "F2Z_110MAX_DIS_2401_stock.bin",
        sha256: "d75f06bab03a5d5c774066b00f5dfb3878c66dee5dfe8e1d795459dbad4740f2",
        storage: .plainDIS(sha256: "6ff14030da2ccf35702efbf585b3330e43b0a1551bc883d290812becc46f3100"),
        size: 423_320, label: "F2z 110 Max 原厂 v2401", thirdParty: false
    )

    static let f2zMaxSpeed = FirmwareAsset(
        fileName: "F2Z_110MAX_DIS_2401_speed.bin",
        sha256: "30f8b20f906e0fbe3b8988970099cb7aa4873ebe4c53358f57671ee8e0fb37e0",
        storage: .plainDIS(sha256: "b2fc3710b887931b9ac720dfdb65e2bd632274091d37075c2fd516387d8eeac6"),
        size: 423_320, label: "F2z 110 Max 显示解速 v2401", thirdParty: false
    )

    static let f2zTft = FirmwareAsset(
        fileName: "F2Z_110MAX_TFT_v342.bin",
        sha256: "65973f1858607d63f0a0f2e98580fcb1f835e1afc5280c5bcfcae788775acfc1",
        storage: .encryptedTFT,
        size: 1_791_552, label: "F2z 110 TFT v342（临时固件）", thirdParty: false,
        tftVersion: "342"
    )

    // MARK: TFT

    static let tftStock = FirmwareAsset(
        fileName: "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin",
        sha256: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa",
        storage: .encryptedTFT,
        size: 1_791_280, label: "TFT 原厂 Z019CYX25E8C8297 v341", thirdParty: false,
        tftVersion: "341"
    )

    // 九号 OTA 原始 0262.bin。车型来自提供该包的 1RDA 车主，尚未实车验证。
    static let mmax2TftStock = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.6.2_stock.bin",
        sha256: "3074f01c5d607b38305743d21bbd27cdf8d16e4d82ef3803379cc81f0d1107fc",
        storage: .encryptedTFT,
        size: 3_971_000, label: "MMAX2 110P · TFT v2.6.2 · 原厂", thirdParty: false,
        tftVersion: "2.6.2"
    )
    static let mmax2TftStockNote = "九号 OTA 原包，仅限 MMAX2 110P（1RDA）。请先核对彩屏硬件和固件版本，实车刷写待验证。"

    static let mmax2TftCardToggle262 = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.6.2_card_toggle.bin",
        sha256: "7a0f2a6cf3da34f9747c24ed740c34a97bac3d64495b4a5f94b9548acf3ab3ea",
        storage: .encryptedTFT,
        size: 3_968_336, label: "MMAX2 110P · TFT v2.6.2 · 投屏小窗开关（默认开启）", thirdParty: true,
        tftVersion: "2.6.2"
    )
    static let mmax2TftCardToggle262Note = "v2.6.2 投屏小窗开关为第三方修改版，仅限 MMAX2 110P（1RDA）。小窗默认开启，关闭后投屏时会隐藏车速、挡位和电量。仅在 QEMU 验证，实车刷写待验证。"

    static let mmax2TftReference = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.5.17_M3_95C_ref_stock.bin",
        sha256: "396e11b09dfaeb65e8ae8b43dce6bb09b0afa0bc03f083a3d3faeb25871bf6ff",
        storage: .encryptedTFT,
        size: 4_006_600, label: "MMAX2 110P · TFT v2.5.17 · 原厂参考", thirdParty: true,
        tftVersion: "2.5.17"
    )

    static let mmax2TftCardToggle = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.5.17_M3_95C_ref_card_toggle.bin",
        sha256: "4f1e95c53e51aba3bdd9f46177e922f0855c27d4ad8784e552a9e183b0c8ec30",
        storage: .encryptedTFT,
        size: 4_015_128, label: "MMAX2 110P · TFT v2.5.17 · 投屏小窗开关（默认开启）", thirdParty: true,
        tftVersion: "2.5.17"
    )

    // 两版都按完整哈希识别外部文件。只有商店版提供这两个包的下载入口。
    static let mmax2TftMarket8_262 = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.6.2_card_toggle_RAW155_Market8_QEMU.bin",
        sha256: "97571fa70ffdef4886c80ffbcfcc5e2f39fc922f9eed58cab64e0dee733b3b1e",
        storage: .encryptedTFT,
        size: 4_081_808, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 155，测试版）",
        thirdParty: true, tftVersion: "2.6.2"
    )

    static let mmax2TftMarket8_257 = FirmwareAsset(
        fileName: "MMAX2_110P_TFT_v2.5.17_M3_95C_ref_card_toggle_RAW155_Market8_QEMU.bin",
        sha256: "0459c7b8c897e0db94acf1f4d37dda149ac31c575a00bc45f8220ae8611bf5e1",
        storage: .encryptedTFT,
        size: 4_115_888, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 155，M3 95C 参考测试版）",
        thirdParty: true, tftVersion: "2.5.17"
    )

    // Identify old imports by their own hash so renamed MKT1 and previous MKT2 files retain
    // the same model, board, authentication and confirmation checks.
    static let previousBuild154_262 = FirmwareAsset(
        fileName: "MKT2_154_262.bin",
        sha256: "8dc3b83b9bdb56d9e8cee06d0f5092bb26edb3e87670b8cfbe910b53600aae4c",
        storage: .encryptedTFT,
        size: 4_081_848, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 154，测试版）",
        thirdParty: true, tftVersion: "2.6.2"
    )

    static let previousBuild153_257 = FirmwareAsset(
        fileName: "MKT2_153_257.bin",
        sha256: "668bdcb507b77eb29bec291f71ae6b91641382ea4346b84a00d50a6a2701f221",
        storage: .encryptedTFT,
        size: 4_115_904, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 153，M3 95C 参考测试版）",
        thirdParty: true, tftVersion: "2.5.17"
    )

    static let previousBuild153_262 = FirmwareAsset(
        fileName: "MKT2_153_262.bin",
        sha256: "d3d10f1749a4f308e9080218a7a5c7f2719ff1ed834ef7b73e1ee6da243c0aa1",
        storage: .encryptedTFT,
        size: 4_081_472, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 153，测试版）",
        thirdParty: true, tftVersion: "2.6.2"
    )

    static let previousBuild152 = [
        FirmwareAsset(
            fileName: "MKT2_152_262.bin",
            sha256: "7d3a8789f93c59d982180d895a0af07f02fb908f42a1185e0545725b1ab16f7e",
            storage: .encryptedTFT,
            size: 4_081_464, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 152，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
        FirmwareAsset(
            fileName: "MKT2_152_257.bin",
            sha256: "4b9057d26f88649af37e6da64ca624bfca8007cbbba9d6fba8e57af017f564de",
            storage: .encryptedTFT,
            size: 4_115_896, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 152，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        )
    ]

    static let previousBuild151 = [
        FirmwareAsset(
            fileName: "MKT2_151_262.bin",
            sha256: "a69b955b2a567634725816b342e7bcd4a116d27f5a2cf07d6f7f0c0c10f565d5",
            storage: .encryptedTFT,
            size: 4_077_944, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 151，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
        FirmwareAsset(
            fileName: "MKT2_151_257.bin",
            sha256: "470c309f5cff674cd2a99f1c670d0f27d295a1546356167fd55073327b091678",
            storage: .encryptedTFT,
            size: 4_113_936, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋真彩子页（Build 151，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        )
    ]

    static let previousBuild150 = [
        FirmwareAsset(
            fileName: "MKT2_150_262.bin",
            sha256: "d8205ebf727d6488b3852edf9f69cab05ecb605b9f7ba9eab3429c04e49480e8",
            storage: .encryptedTFT,
            size: 4_076_640, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋通用子页（Build 150，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
        FirmwareAsset(
            fileName: "MKT2_150_257.bin",
            sha256: "a8a03a2e05664f8650f32f9dbb950e5c5040fa84ffb09a80afbe659ce6a1bd17",
            storage: .encryptedTFT,
            size: 4_113_808, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表＋通用子页（Build 150，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        )
    ]

    static let previousPageAssets = [
        FirmwareAsset(
            fileName: "MKT2_149_262.bin",
            sha256: "e4cd055d3855b912fb80b77d88ff5b91165bd7b18637cc9d2151597fc0ba6776",
            storage: .encryptedTFT,
            size: 4_072_440, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 149，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
        FirmwareAsset(
            fileName: "MKT2_148_257.bin",
            sha256: "0e85b2fa56531886caee30839edc5c736423f94d023168219161afa7baa0f29a",
            storage: .encryptedTFT,
            size: 4_111_192, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 148，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        )
    ]

    static let previousBuild148 = [
        FirmwareAsset(
            fileName: "MKT2_148_262.bin",
            sha256: "1b39c1a74a1e16cade256b6060e93fdf498a9790b1d36d577eda161be1882479",
            storage: .encryptedTFT,
            size: 4_072_136, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 148，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        )
    ]

    static let previousBuild147 = [
        FirmwareAsset(
            fileName: "MKT2_147_257.bin",
            sha256: "79464a84ef718982592a28217004d42362c61c064481a814802c04edf773412f",
            storage: .encryptedTFT,
            size: 4_110_952, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 147，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        ),
        FirmwareAsset(
            fileName: "MKT2_147_262.bin",
            sha256: "c6cb3f67681bed8a73050f53180764e2a4c8f34a65831868eaf2641c8ba831c3",
            storage: .encryptedTFT,
            size: 4_071_976, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 147，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
    ]
    static let previousBuild146 = [
        FirmwareAsset(
            fileName: "MKT2_146_257.bin",
            sha256: "cb057a56ed68b1ee4449308382d392060e2ecbe8f7b04e1bd36ca27bbe2d9edf",
            storage: .encryptedTFT,
            size: 4_109_824, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 146，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        ),
        FirmwareAsset(
            fileName: "MKT2_146_262.bin",
            sha256: "ac8a19a9165fe2c6ccde742857f5638b17990fbb19fa21b605de60a221a4cc50",
            storage: .encryptedTFT,
            size: 4_070_944, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 146，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
    ]
    static let previousBuild145 = [
        FirmwareAsset(
            fileName: "MKT2_145_257.bin",
            sha256: "cbac645facd4864eebe5fa789420b7e817248196a7e7ef1c44331c864888e62f",
            storage: .encryptedTFT,
            size: 4_106_880, label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 145，M3 95C 参考测试版）",
            thirdParty: true, tftVersion: "2.5.17"
        ),
        FirmwareAsset(
            fileName: "MKT2_145_262.bin",
            sha256: "92ee4314c52c1ee4ad3756b6a13fa3f9c089fb6d6fa09346b869d5822ef9d05e",
            storage: .encryptedTFT,
            size: 4_069_448, label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 145，测试版）",
            thirdParty: true, tftVersion: "2.6.2"
        ),
    ]
    fileprivate static let previousBuild14x: [FirmwareAsset] = [
        FirmwareAsset(fileName: "MKT2_144_257.bin",
                      sha256: "a2013398b03dfe53fea980af3e5b6ef0627c9795f630907790056febde5921c2",
                      storage: .encryptedTFT, size: 4_091_920,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 144，M3 95C 参考测试版）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT2_144_262.bin",
                      sha256: "dbc3f004b975d2d14746fe182c3c307f89134810c1a1233c03774f3838c66cbc",
                      storage: .encryptedTFT, size: 4_052_944,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 真彩主表（Build 144，测试版）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_143_262.bin",
                      sha256: "2d31ee28bb4e5b025a59c6a03a95e39bcfa4e9fe01fff059911ca255c9d47af0",
                      storage: .encryptedTFT, size: 4_049_440,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 143）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_143_257.bin",
                      sha256: "9d313e56fc0e9456d74b6ba59518aa64e7898ae8ef6fe99a579ade4a9acbaaa5",
                      storage: .encryptedTFT, size: 4_085_944,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 143，M3 95C 参考）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT2_137_262.bin",
                      sha256: "7c03b3647d65465dc308428686c596fbc47f528792c32c876d8a023ed9f88648",
                      storage: .encryptedTFT, size: 4_048_944,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 137）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_137_257.bin",
                      sha256: "72c9fb6cea35c811f83238b106c04c554511f5772b1320ee0605f61a55782638",
                      storage: .encryptedTFT, size: 4_085_240,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 137，M3 95C 参考）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT2_136_262.bin",
                      sha256: "8b160bc7a4ef75cdf92fb4400e644e260b2a65fe68037cf05b97cbaa8141eaa9",
                      storage: .encryptedTFT, size: 4_048_160,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 136）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_136_257.bin",
                      sha256: "aa391bca03a6831585594d67d9e5ae29f5bc3f33780d4ed37277bbabaec86e50",
                      storage: .encryptedTFT, size: 4_084_224,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 RAW 动效版（Build 136，M3 95C 参考）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT2_135_262.bin",
                      sha256: "64001b832cec642ca7d472013cc46d6f604f054a578338b93f44d39d13ebfa1a",
                      storage: .encryptedTFT, size: 4_000_768,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2 动效版（Build 135）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_135_257.bin",
                      sha256: "424e1af10496fe113c000ad532547d97b43a8e0518eef385fc471c2c4ff6cbb0",
                      storage: .encryptedTFT, size: 4_039_192,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2 动效版（Build 135，M3 95C 参考）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT2_134_262.bin",
                      sha256: "4aae5bbfb75627a4b83a4784a5966e1a899dbc0f995fb90696a8b9f319c387d2",
                      storage: .encryptedTFT, size: 3_999_688,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT2（旧版主表）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT2_134_257.bin",
                      sha256: "ca8f43979052a40de9daff7814cf4d03760422cc70b1f38bd30433e5d03b1887",
                      storage: .encryptedTFT, size: 4_037_232,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT2（M3 95C 参考旧版主表）",
                      thirdParty: true, tftVersion: "2.5.17"),
        FirmwareAsset(fileName: "MKT1_262.bin",
                      sha256: "f0291d489447f7ff115bef53527904b6b093d4ce4ce1b03c17230b61918da0bc",
                      storage: .encryptedTFT, size: 3_998_064,
                      label: "MMAX2 110P · TFT v2.6.2 · 八槽主题上传＋投屏小窗开关 · MKT1（旧版）",
                      thirdParty: true, tftVersion: "2.6.2"),
        FirmwareAsset(fileName: "MKT1_257.bin",
                      sha256: "473c11c1a72d9a28f8d7a6a023ad559b02eed8c352b162dca37e7d5d7da84ec9",
                      storage: .encryptedTFT, size: 4_034_344,
                      label: "MMAX2 110P · TFT v2.5.17 · 八槽主题上传＋投屏小窗开关 · MKT1（M3 95C 参考旧版）",
                      thirdParty: true, tftVersion: "2.5.17")
    ]

    fileprivate static let previousBuildOlder: [FirmwareAsset] =
        [previousBuild154_262, previousBuild153_257, previousBuild153_262]
        + previousBuild152 + previousBuild151 + previousBuild150

    fileprivate static let previousBuildMid: [FirmwareAsset] =
        previousPageAssets + previousBuild148 + previousBuild147
        + previousBuild146 + previousBuild145

    static let priorMarket8Assets = previousBuildOlder + previousBuildMid + previousBuild14x
    static let market8Assets = [mmax2TftMarket8_262, mmax2TftMarket8_257] + priorMarket8Assets

    static func market8Note(for asset: FirmwareAsset) -> String {
        let source = asset.tftVersion == "2.5.17" ? "底包来自 M3 95C，尚未确认与 MMAX2 110P 的硬件兼容性。" : ""
        return "八槽主题上传测试版，仅限 MMAX2 110P（1RDA）。" + source
            + "仅在 QEMU 模拟验证，未实车验证。请核对硬件和版本，刷错可能导致仪表无法启动。投屏小窗默认开启，关闭会隐藏车速、挡位和电量。"
    }

    // MARK: - 选择

    static let cz90Stock = FirmwareAsset(
        fileName: "CZ90_DIS_v1323_stock.bin",
        sha256: "9d214c1871fc2f4217e8e72eb7333d0ec6d1dfb6f70e89661e22c0fe2106c88d",
        storage: .plainDIS(sha256: "8353c82b25027628ad29e04513b68507a7e497ed3da113e5459512404b0fc219"),
        size: 438_024, label: "Cz90 DIS v1323 原厂", thirdParty: false
    )

    static let cz90Speed = FirmwareAsset(
        fileName: "CZ90_DIS_v1323_speed.bin",
        sha256: "657e0498c52c3b9372eb41b84afc8543b04ec82545c63aaaa23d6df0c9bae927",
        storage: .plainDIS(sha256: "6c63cccad601be4c2c7ea2e54a4a56245835993a14377b36582335bdaa58903e"),
        size: 438_024, label: "Cz90 DIS v1323 显示解速（第三方用户上传）", thirdParty: true
    )

    static let mz3StockTft = FirmwareAsset(
        fileName: "MZ3_30_TFT_v607_stock.bin",
        sha256: "3b5a729d2f7977b278bd0588fa9f93934cd593255ccc00df68ff369f127c4034",
        storage: .encryptedTFT,
        size: 4_019_008, label: "MZ3 30 TFT 原厂 v607（v2.5.15）", thirdParty: false,
        tftVersion: "607"
    )

    static let mzmax2025Stock = mzmix25Stock.labeled("MZMAX2025 原厂 DIS v3.1.5（共用载荷）")
    static let mzmax2025StockTft = mz3StockTft.labeled("MZMAX2025 原厂 TFT v607（共用载荷）")

    static let mz3TftEgg = FirmwareAsset(
        fileName: "MZ3_30_TFT_v607_egg.bin",
        sha256: "7f2810f16761186f21523a213d3c5a3bdf3430c1408f0dd57ff5a4ada0223d93",
        storage: .encryptedTFT,
        size: 3_891_272, label: "MZ3 30 TFT 彩蛋版 v607", thirdParty: false,
        tftVersion: "607"
    )

    /// 配合 0xFE 开关：刷入后才能在仪表菜单里切换速度显示。
    static let mz3SpeedToggle = FirmwareAsset(
        fileName: "MZ3_30_speed_toggle.bin",
        sha256: "2525ee29e400560ed312f5c793b0e392b3385cfd13959441069f72be44a22919",
        storage: .plainDIS(sha256: "1a800ced1f2185e8d5dba4b74e215a5d8bda9aec619fffef0c204d5629008d4a"),
        size: 418_160, label: "MZ3 30 可控速度显示固件", thirdParty: false
    )

    static let mmax110mk2Stock = FirmwareAsset(
        fileName: "MMAX110_MK2_stock.bin",
        sha256: "ebfda3f868fcdd394e24c63cf28a8d69da78b1d9cd8ca5d5e1b7e5a50c9cbb86",
        storage: .plainDIS(sha256: "2bfe3a328c14d395d2e60f06c2b1bcee48c4d9224c8bf41ffd6c63b1575a08ec"),
        size: 434_656, label: "MMAX110 Mk2 DIS 原厂（用户提供）", thirdParty: true
    )

    static func stock(for profile: FirmwareProfile) -> FirmwareAsset? {
        switch profile {
        case .mzmix2024, .untested: return disStock
        case .mzmax2025: return mzmax2025Stock
        case .mz3_30: return mz3Original
        case .fz3_110: return fz3Stock
        case .fz330: return fz330Stock
        case .cz90: return cz90Stock
        case .mmax2: return mmax2Stock
        case .mmax110mk2: return mmax110mk2Stock
        case .mzmix25: return mzmix25Stock
        case .f2z110: return f2zStock
        case .f2z110max: return f2zMaxStock
        case .nzmix: return nzmixStock
        case .f90m: return f90mStock
        case .vzmix: return vzmixStock
        case .mz1_30: return mz1Stock
        }
    }

    static func speed(for profile: FirmwareProfile) -> FirmwareAsset? {
        switch profile {
        case .mzmix2024, .untested: return disSpeed
        case .mzmax2025: return mzmax2025Candidate
        case .mz3_30: return mz3Speed
        case .fz3_110: return fz3Speed
        case .fz330: return fz330Speed
        case .cz90: return cz90Speed
        case .mmax2: return mmax2Speed
        case .mmax110mk2: return nil
        case .mzmix25: return mzmix25Speed
        case .f2z110: return f2zSpeed
        case .f2z110max: return f2zMaxSpeed
        case .nzmix: return nzmixDisplay
        case .f90m: return f90mSpeed
        case .vzmix: return vzmixSpeed
        case .mz1_30: return mz1Speed
        }
    }

    static func voltage(for profile: FirmwareProfile, stock: Bool) -> FirmwareAsset? {
        switch profile {
        case .mzmix2024: return stock ? disVoltageV1Stock : disVoltageV1Unlock
        case .untested: return stock ? disVoltageV2Stock : disVoltageV2Unlock
        default: return nil
        }
    }

    static func tft(for profile: FirmwareProfile) -> FirmwareAsset? {
        switch profile {
        case .mzmix2024, .untested: return tftStock
        case .f2z110: return f2zTft
        case .mmax2: return mmax2TftStock
        case .mzmax2025: return mzmax2025StockTft
        case .mz3_30, .fz3_110, .fz330: return mz3StockTft
        default: return nil
        }
    }

    static func tftLabel(for profile: FirmwareProfile) -> String? {
        switch profile {
        case .fz3_110: return "Fz3 110 原厂 TFT v607（v2.5.15）"
        case .fz330: return "FZ330 原厂 TFT v2.5.15"
        default: return tft(for: profile)?.label
        }
    }

    /// 只有 F2z 有救砖包：用 MZ2024 引导头包住 F2Z v865 载荷，
    /// 给那些被原厂 MZ2024 DIS 引导层拒绝 raw F2ZVCU 的车用。
    static func rescue(for profile: FirmwareProfile) -> FirmwareAsset? {
        profile == .f2z110 ? f2zRescue : nil
    }

    static func assets(for profile: FirmwareProfile) -> [FirmwareAsset] {
        var assets = [
            stock(for: profile), speed(for: profile),
            voltage(for: profile, stock: true), voltage(for: profile, stock: false),
            rescue(for: profile), tft(for: profile),
        ].compactMap { $0 }
        switch profile {
        case .mzmix2024:
            assets += [lightingFirmwareV14, lightingFirmwareV13, lightingFirmwareV12, lightingFirmware, mzMixPowerPanel]
            assets += [mzMixPowerPanelV17, lightingMagicV5]
            assets += mzMixThemes
            assets += mzMixCollectedTfts
        case .mz3_30:
            assets += [mz3SpeedToggle, mz3TftEgg]
        case .mmax2:
            assets.append(mmax2TftCardToggle262)
            #if THEME_STORE && !NTM_LOCAL
            assets.append(mmax2TftMarket8_262)
            #endif
            assets += [mmax2TftReference, mmax2TftCardToggle]
            #if THEME_STORE && !NTM_LOCAL
            assets.append(mmax2TftMarket8_257)
            #endif
        case .nzmix:
            assets.append(nzmixPurpleStrobe)
        default:
            break
        }
        return assets
    }

    static func tftGroups(for profile: FirmwareProfile) -> [TFTVersionGroup] {
        let screens = assets(for: profile).filter { $0.storage == .encryptedTFT }
        let grouped = Dictionary(grouping: screens) { asset in
            // The shared v607 image is advertised as v2.5.15 on FZ330.
            if profile == .fz330 && asset.fileName == mz3StockTft.fileName { return "2.5.15" }
            return asset.tftVersion ?? ""
        }
        return grouped.map { TFTVersionGroup(version: $0.key, assets: $0.value) }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }

    // MARK: - 读取与校验

    static func validate(_ asset: FirmwareAsset) throws {
        _ = try verifiedBIN(asset)
    }

    static func load(_ asset: FirmwareAsset) throws -> Data {
        guard asset.storage != .verificationOnly else {
            throw BLEError.message("原始 BIN 的固件封装尚未通过校验，已阻止写入")
        }
        return try verifiedBIN(asset)
    }

    private static func verifiedBIN(_ asset: FirmwareAsset) throws -> Data {
        guard let data = FirmwareFiles.read(asset) else {
            throw BLEError.message("请先在固件列表下载该文件，再连接仪表热点。")
        }
        return try verifiedBIN(asset, data: data)
    }

    static func verifiedBIN(_ asset: FirmwareAsset, data: Data) throws -> Data {
        switch asset.storage {
        case .encryptedTFT, .verificationOnly:
            // Wi-Fi 与蓝牙共用同一份原始 BIN。校验后不做解密、重加密或补齐。
            guard data.count == asset.size, sha256Hex(data) == asset.sha256 else {
                throw BLEError.message("原始固件大小或 SHA-256 校验失败，已阻止写入")
            }
            return data
        case .plainDIS(let plainSha256):
            guard data.count == asset.size - 4 else {
                throw BLEError.message("固件大小不符（\(data.count + 4) ≠ \(asset.size)），已阻止写入")
            }
            guard sha256Hex(data) == plainSha256 else {
                throw BLEError.message("明文固件 SHA-256 校验失败，已阻止写入")
            }
            let encrypted = NinebotTEA().encrypt(data)
            guard encrypted.count == asset.size, sha256Hex(encrypted) == asset.sha256 else {
                throw BLEError.message("重新加密结果与原始包不一致，已阻止写入")
            }
            return encrypted
        }
    }

    static func expectedPlainSize(_ name: String) -> Int? {
        knownDISAssets.first { $0.bundledFileName == name }.map { $0.size - 4 }
    }

    static func readBundled(_ fileName: String) -> Data? {
        if fileName == F2ZLightingGenerator.baseName {
            return FirmwareFiles.read(FirmwareAsset(fileName: fileName, sha256: F2ZLightingGenerator.baseHash,
                                                    storage: .verificationOnly, size: 430_156, label: "", thirdParty: false))
        }
        #if !THEME_STORE || NTM_LOCAL
        if market8Assets.contains(where: { $0.fileName == fileName }) { return nil }
        #endif
        guard let asset = (knownDISAssets + knownTFTAssets).first(where: { $0.bundledFileName == fileName }) else { return nil }
        return FirmwareFiles.read(asset)
    }

    static func loadExternal(url: URL, isTFT: Bool) throws -> CustomFirmware {
        try loadExternal(data: Data(contentsOf: url), name: url.lastPathComponent, isTFT: isTFT)
    }

    static func loadExternal(data: Data, name: String, isTFT: Bool) throws -> CustomFirmware {
        guard !data.isEmpty else { throw BLEError.message("固件文件为空") }
        let sha256 = sha256Hex(data)
        guard !matchesV341Theme(data),
              !data.starts(with: "U02O".utf8),
              sha256 != "185f5b1861c8e3411ed07c4a3c08068298459847311af92e5bb09681e86c763c" else {
            throw BLEError.message("原始素材不能直接写入，请选择完整的 TFT 固件。")
        }
        var label = try externalFirmwareLabel(sha256: sha256, isTFT: isTFT)
        let entry = FirmwareIndex.local().entries.first { $0.sha256 == sha256 }
        if let entry, !entry.isBase {
            guard entry.isTFT == isTFT else { throw BLEError.message("所选文件与 DIS / TFT 写入目标不符。") }
            if label == nil { label = entry.displayName }
        }
        var isV341Theme = false
        guard sha256 != F2ZLightingGenerator.baseHash, !F2ZLightingGenerator.hasLightingMarker(data) else {
            throw BLEError.message("F2z 灯效底包不能直接写入，请先用灯效生成器生成 DIS 固件。")
        }
        var lighting: F2ZLightingConfig?

        // Preserve raw imports with a short tail. Never pad, strip or re-encode the bytes sent to the device.
        let checked: Bool
        if data.count.isMultiple(of: 8) {
            let plain: Data
            do {
                plain = try NinebotTEA().decrypt(data)
            } catch {
                throw BLEError.message("固件容器校验失败，文件可能损坏或格式不受支持，已拒绝导入。")
            }
            checked = true
            isV341Theme = matchesV341Theme(plain)
            if isV341Theme {
                guard isTFT else { throw BLEError.message("MZMIX2024 主题仅用于 TFT，不能导入 DIS。") }
                try validateV341Image(plain)
                if label == nil { label = "MZMIX2024 · TFT v341 · 自定义主题（第三方）" }
            }
            lighting = try F2ZLightingGenerator.recognize(plain)
            if lighting != nil {
                guard !isTFT else { throw BLEError.message("F2z 110 Max 灯效包仅用于 DIS，不能导入 TFT。") }
                label = F2ZLightingGenerator.label
            }
        } else {
            checked = false
        }
        if !isV341Theme, name.lowercased().hasPrefix("tft_mzmix24_"),
           name.localizedCaseInsensitiveContains("_workshop_") || name.localizedCaseInsensitiveContains("_overlay_") ||
            (name.localizedCaseInsensitiveContains("_custom_") && name.localizedCaseInsensitiveContains("_menu8_")) {
            throw BLEError.message("文件名与 TFT 主题内容不符，请检查来源和版本。")
        }
        if F2ZLightingGenerator.looksLikePackage(name), lighting == nil {
            throw BLEError.message("文件名标记为 F2z 110 Max 灯效包，但内容未通过该版本的校验。")
        }
        return CustomFirmware(name: name, data: data, sha256: sha256, knownLabel: label,
                              containerChecked: checked, f2zLighting: lighting, isV341Theme: isV341Theme,
                              indexedMarket: entry?.isMarket == true ? entry?.asset : nil)
    }

    // 旧版主题包的内容会随壁纸和布局变化。两类底包都有一段不参与配置的固定资源。
    // 仅用它识别改名后的包、收紧写入限制，不能据此断言整包通过了原厂校验。
    private static func matchesV341Theme(_ plain: Data) -> Bool {
        let expected: String
        switch plain.count {
        case 1_791_276, 1_804_588: // v341 overlay，含或不含追加菜单
            expected = "e492fff7d38f918611f3eb1d27a569f7625fc1e227ccc73395af474c4b17e90d"
        case 1_813_732: // Menu8 主题
            expected = "be790513faecd4617c5572b89104aaeedcaa167f2541f21fb74ab1e918a16317"
        default: return false
        }
        return plain.starts(with: "RAW4TFT".utf8) && sha256Hex(plain.subdata(in: 753_276..<757_372)) == expected
    }

    // 采样范围遵循Menu8 主题头的内容长度。容器末尾的对齐字节不属于内容。
    private static func v341SampledCRC(_ plain: Data) throws -> UInt32 {
        let end = 1024 + Int(plain.u32le(12))
        guard end > 1024, end <= plain.count, plain.count - end < 4,
              plain.suffix(plain.count - end).allSatisfy({ $0 == 0 }) else {
            throw BLEError.message("TFT 固件声明长度或填充异常。")
        }
        var sample = [UInt8]()
        for start in [0x400, 0xFFF] {
            for i in stride(from: start, to: end, by: 0x1000) { sample.append(plain[plain.startIndex + i]) }
        }
        sample.append(contentsOf: plain.slice(end - end % 0x1000, end))
        return sample.withUnsafeBufferPointer {
            UInt32(crc32(0, $0.baseAddress, uInt($0.count)))
        }
    }

    private static func validateV341Image(_ plain: Data) throws {
        try validateV341Bitmap(plain)
        let crc = try v341SampledCRC(plain)
        let end = 1024 + Int(plain.u32le(12))
        guard crc == plain.u32le(16), md5(plain.slice(1024, end)) == plain.slice(28, 44) else {
            throw BLEError.message("TFT 固件内容校验失败，请核对原文件。")
        }
    }

    // 布局补丁与壁纸相邻。整包校验成功也可能存在压缩图尾部被覆盖的情况。
    private static func validateV341Bitmap(_ plain: Data) throws {
        guard plain.count >= 1_786_700 else {
            throw BLEError.message("TFT 壁纸数据不完整，请核对原文件。")
        }
        let offset = 0x16B940
        let header = plain.slice(offset, offset + 48)
        let length = Int(header.u32le(28))
        let width = header.u16le(8), height = header.u16le(10)
        guard plain.u32le(1_786_696) == 0x0C193940,
              header.starts(with: "LZPI".utf8),
              (1...240).contains(width), (1...320).contains(height),
              plain.count != 1_813_732 || (width == 240 && height == 118),
              Int(header.u32le(36)) == width * height * 2,
              (3...30_298).contains(length),
              bitmapAdler32(header.slice(12, 44)) == header.u32le(44) else {
            throw BLEError.message("TFT 壁纸头部或尺寸异常，已拒绝该固件。")
        }
        let compressed = plain.slice(offset + 48, offset + 48 + length)
        guard compressed.count == length, compressed.suffix(3).elementsEqual([0x11, 0, 0]),
              bitmapAdler32(compressed) == header.u32le(32),
              let decoded = LZPIReader.decode(compressed.byteArray, limit: width * height * 2),
              decoded.count == width * height * 2,
              bitmapAdler32(decoded) == header.u32le(40) else {
            throw BLEError.message("TFT 壁纸数据损坏或被布局覆盖，请核对原文件。")
        }
    }

    private static func bitmapAdler32<Bytes: Sequence>(_ data: Bytes) -> UInt32 where Bytes.Element == UInt8 {
        var a: UInt32 = 1, b: UInt32 = 0
        for v in data {
            a = (a + UInt32(v)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    // Reject retired TFT images even if selected through the DIS importer.
    private static let retiredTFTHashes: Set<String> = [
        "118da1b5c89878569c3b4229da0189fb0aa76cfa2024732cd48f87e06ab3772b",
        "307c516bbffe4619661948175d943a4b8e32e494b2f229700e60fc4a478266c9",
        "f5c44dda8567b282472304ea97029e3a687de30df9f527a8e92e6b085e040389",
    ]

    static func externalFirmwareLabel(sha256: String, isTFT: Bool) throws -> String? {
        if retiredTFTHashes.contains(sha256) {
            throw BLEError.message("该开机动画固件已被禁用")
        }
        if !isTFT && market8Assets.contains(where: { $0.sha256 == sha256 }) {
            throw BLEError.message("八槽主题上传固件仅用于 TFT，不能导入 DIS。")
        }
        if !isTFT && (sha256 == mmax2TftStock.sha256 || sha256 == mmax2TftCardToggle262.sha256) {
            throw BLEError.message("这是 MMAX2 110P 的 TFT v2.6.2 固件，请从自定义 TFT 入口选择。")
        }
        if let pair = mzMixPairInfo(sha256: sha256) {
            guard pair.isTFT == isTFT else { throw BLEError.message("MZMIX2024 菜单配套固件与所选板型不符。") }
            return pair.label
        }
        let assets = isTFT ? knownTFTAssets : knownDISAssets
        return assets.first { $0.sha256 == sha256 }?.label
    }

    private static let knownTFTAssets = [
        tftStock, f2zTft, mz3StockTft.labeled("TFT 原厂 v607（v2.5.15，共用载荷）"),
        mz3TftEgg, mzMixPowerPanel, mzMixPowerPanelV17, mmax2TftStock, mmax2TftCardToggle262, mmax2TftReference,
        mmax2TftCardToggle,
    ] + mzMixThemes + mzMixCollectedTfts + market8Assets

    private static let knownDISAssets = [
        mzmix25Stock.labeled("DIS 原厂 v3.1.5（MZ MIX 25 与 MZMAX2025 共用载荷）"),
        lightingFirmware, lightingFirmwareV12, lightingFirmwareV13, lightingFirmwareV14, lightingMagicV5,
        mz3SpeedToggle, nzmixPurpleStrobe,
    ] + FirmwareProfile.allCases.flatMap { profile in
        [stock(for: profile), speed(for: profile), voltage(for: profile, stock: true),
         voltage(for: profile, stock: false), rescue(for: profile)].compactMap { $0 }
    }
}
