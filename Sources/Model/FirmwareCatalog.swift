//
//  FirmwareCatalog.swift
//  NinebotDebug
//
//  内置固件清单 + SHA-256 白名单。写入前必须命中白名单，否则只允许走“自定义文件”入口。
//

import Foundation

struct FirmwareItem: Identifiable, Hashable {

    enum Kind: String {
        case dis = "DIS"
        case tft = "TFT"
    }

    let id: String
    let title: String
    let kind: Kind
    let assetName: String
    let sha256: String
    let expectedSize: Int
    let note: String
    let isRescue: Bool
    let isSpeedVariant: Bool
    let isVoltageVariant: Bool

    var displayName: String { "\(kind.rawValue) · \(title)" }
}

struct FirmwareProfile: Identifiable {
    let id: String
    let displayName: String
    let voltageSource: String
    let disItems: [FirmwareItem]
    let tftItems: [FirmwareItem]

    var hasTFT: Bool { !tftItems.isEmpty }
}

enum FirmwareCatalogError: LocalizedError {
    case missingAsset(String)
    case unreadable(String)
    case checksumMismatch(name: String, expected: String, actual: String)
    case teaVerificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAsset(let name):
            return "内置固件缺失：\(name)"
        case .unreadable(let name):
            return "无法读取固件文件：\(name)"
        case .checksumMismatch(let name, let expected, let actual):
            return "固件校验失败：\(name)\n期望 \(expected)\n实际 \(actual)"
        case .teaVerificationFailed(let name):
            return "TEA 容器校验失败：\(name)"
        }
    }
}

enum FirmwareCatalog {

    // MARK: - 方案名

    static let profileMZMIX2024 = "MZMIX2024"
    static let profileMZMIXUntested = "未测试固件"
    static let profileMZ3 = "MZ3 30"
    static let profileMMAX2 = "Mmax2 110P"
    static let profileMZMIX25 = "MZ MIX 25"
    static let profileF2Z110 = "F2z 110"
    static let profileF2Z110MAX = "F2z 110 Max"

    // MARK: - 固件项

    private enum Asset {
        static let disStock = "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin"
        static let disSpeed = "DIS_WMDLB25FKA0960_v601_speed.bin"
        static let disUnlockVoltageV1 = "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v1_blueEncrypt.bin"
        static let disUnlockVoltageV2 = "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v2_index33_blueEncrypt.bin"
        static let disStockVoltageV1 = "DIS_WMDLB25FKA0960_v601_time_voltage_v1_blueEncrypt.bin"
        static let disStockVoltageV2 = "DIS_WMDLB25FKA0960_v601_time_voltage_v2_index33_blueEncrypt.bin"
        static let mz330Original = "MZ3_30_original.bin"
        static let mz330Speed = "MZ3_30_speed.bin"
        static let mmax2Stock = "MMAX2_110P_stock.bin"
        static let mmax2Speed = "MMAX2_110P_speed.bin"
        static let mzmix25Stock = "MZMIX25_stock.bin"
        static let mzmix25Speed = "MZMIX25_speed.bin"
        static let tftStock = "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin"
        static let f2zTFT = "F2Z_110MAX_TFT_v342.bin"
        static let f2zDISStock = "F2Z_DIS_v865_stock.bin"
        static let f2zDISRescue = "F2Z_DIS_v865_rescue.bin"
        static let f2zDISSpeed = "F2Z_DIS_v865_25.bin"
        static let f2zMaxDISStock = "F2Z_110MAX_DIS_2401_stock.bin"
        static let f2zMaxDISSpeed = "F2Z_110MAX_DIS_2401_speed.bin"
    }

    // MARK: - 方案

    static let profiles: [FirmwareProfile] = [
        FirmwareProfile(
            id: profileMZMIXUntested,
            displayName: "未测试固件（WMDLB25FKA0960 v601）",
            voltageSource: "电压源 0x33（与保护板一致）",
            disItems: [
                dis(title: "原厂显示 v601", asset: Asset.disStock,
                    sha: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5",
                    size: 385024, note: "官方完整显示固件，用于回滚"),
                dis(title: "只改速度显示", asset: Asset.disSpeed,
                    sha: "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973",
                    size: 385024, note: "仅修改速度显示，不动其它界面元素", speed: true),
                dis(title: "全屏动画 v4 + 时间电压 V2", asset: Asset.disUnlockVoltageV2,
                    sha: "eefcb3c7a4a13f295e041a79b0ff09ac0cc434e37a0f8db7102446c5ae1c74dc",
                    size: 385024, note: "解锁全屏动画，电压源 0x33", voltage: true),
                dis(title: "时间电压 V2（原厂动画）", asset: Asset.disStockVoltageV2,
                    sha: "9374be930b5c176270a3c2e0001a9fbfe8b1ac5095c890a1db170822beaf23e5",
                    size: 385024, note: "原厂动画，时间电压显示，电压源 0x33", voltage: true),
                dis(title: "全屏动画 v4 + 时间电压 V1", asset: Asset.disUnlockVoltageV1,
                    sha: "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260",
                    size: 385024, note: "解锁全屏动画，电压源 0xB1", voltage: true),
                dis(title: "时间电压 V1（原厂动画）", asset: Asset.disStockVoltageV1,
                    sha: "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a",
                    size: 385024, note: "原厂动画，时间电压显示，电压源 0xB1", voltage: true)
            ],
            tftItems: [
                tft(title: "原厂 TFT v341", asset: Asset.tftStock,
                    sha: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa",
                    size: 1791280, note: "Z019CYX25E8C8297 原厂仪表固件，用于回滚")
            ]
        ),
        FirmwareProfile(
            id: profileMZMIX2024,
            displayName: "MZMIX2024（原电压源 0xB1）",
            voltageSource: "电压源 0xB1（原车电压采样）",
            disItems: [
                dis(title: "原厂显示 v601", asset: Asset.disStock,
                    sha: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5",
                    size: 385024, note: "官方完整显示固件，用于回滚"),
                dis(title: "只改速度显示", asset: Asset.disSpeed,
                    sha: "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973",
                    size: 385024, note: "仅修改速度显示，不动其它界面元素", speed: true),
                dis(title: "全屏动画 v4 + 时间电压 V1", asset: Asset.disUnlockVoltageV1,
                    sha: "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260",
                    size: 385024, note: "解锁全屏动画，电压源 0xB1", voltage: true),
                dis(title: "时间电压 V1（原厂动画）", asset: Asset.disStockVoltageV1,
                    sha: "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a",
                    size: 385024, note: "原厂动画，时间电压显示，电压源 0xB1", voltage: true)
            ],
            tftItems: [
                tft(title: "原厂 TFT v341", asset: Asset.tftStock,
                    sha: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa",
                    size: 1791280, note: "Z019CYX25E8C8297 原厂仪表固件，用于回滚")
            ]
        ),
        FirmwareProfile(
            id: profileMZ3,
            displayName: "MZ3 30（v2.37.8412）",
            voltageSource: "按车型出厂电压源",
            disItems: [
                dis(title: "原厂 v2.37.8412", asset: Asset.mz330Original,
                    sha: "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac",
                    size: 418104, note: "Mz3 30 原厂固件，用于回滚"),
                dis(title: "解速版", asset: Asset.mz330Speed,
                    sha: "120cae28f60ea52fcf0f595800867916f84127822aebfc741eb09438649a6d24",
                    size: 418104, note: "第三方用户上传的解速固件", speed: true)
            ],
            tftItems: []
        ),
        FirmwareProfile(
            id: profileMMAX2,
            displayName: "Mmax2 110P（v6.4.1）",
            voltageSource: "按车型出厂电压源",
            disItems: [
                dis(title: "原厂 v6.4.1", asset: Asset.mmax2Stock,
                    sha: "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c",
                    size: 431312, note: "MMAX2 110P 原厂固件，用于回滚"),
                dis(title: "解速版", asset: Asset.mmax2Speed,
                    sha: "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641",
                    size: 431312, note: "第三方用户上传的解速固件", speed: true)
            ],
            tftItems: []
        ),
        FirmwareProfile(
            id: profileMZMIX25,
            displayName: "MZ MIX 25（v3.1.5）",
            voltageSource: "按车型出厂电压源",
            disItems: [
                dis(title: "原厂 v3.1.5", asset: Asset.mzmix25Stock,
                    sha: "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe",
                    size: 412736, note: "MZ MIX 25 原厂固件，用于回滚"),
                dis(title: "解速版", asset: Asset.mzmix25Speed,
                    sha: "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc",
                    size: 412736, note: "第三方用户上传的解速固件", speed: true)
            ],
            tftItems: []
        ),
        FirmwareProfile(
            id: profileF2Z110,
            displayName: "F2z 110（DIS v865）",
            voltageSource: "按车型出厂电压源",
            disItems: [
                dis(title: "原厂 v865", asset: Asset.f2zDISStock,
                    sha: "67550fb0783ce6d202b0437d656d4a0c5049b34d567785166303061c66bea9d4",
                    size: 412840, note: "F2z 110 原厂显示固件，用于回滚"),
                dis(title: "救援固件 v865", asset: Asset.f2zDISRescue,
                    sha: "3737f0a709b95820035c4f44ec458784eaab8545e5068dded0aa653a5baf72c9",
                    size: 412840, note: "刷写异常时用于恢复", rescue: true),
                dis(title: "解速版 v865", asset: Asset.f2zDISSpeed,
                    sha: "8ada27246f41818f41cc9333c0eff4798119b578fa7abb0e6c61165f21861672",
                    size: 412840, note: "第三方用户上传的解速固件", speed: true)
            ],
            tftItems: [
                tft(title: "TFT v342", asset: Asset.f2zTFT,
                    sha: "65973f1858607d63f0a0f2e98580fcb1f835e1afc5280c5bcfcae788775acfc1",
                    size: 1791552, note: "F2z 110 仪表固件")
            ]
        ),
        FirmwareProfile(
            id: profileF2Z110MAX,
            displayName: "F2z 110 Max（DIS 2401）",
            voltageSource: "按车型出厂电压源",
            disItems: [
                dis(title: "原厂 2401", asset: Asset.f2zMaxDISStock,
                    sha: "d75f06bab03a5d5c774066b00f5dfb3878c66dee5dfe8e1d795459dbad4740f2",
                    size: 423320, note: "F2z 110 Max 原厂显示固件，用于回滚"),
                dis(title: "显示解锁 2401", asset: Asset.f2zMaxDISSpeed,
                    sha: "30f8b20f906e0fbe3b8988970099cb7aa4873ebe4c53358f57671ee8e0fb37e0",
                    size: 423320, note: "第三方用户上传的显示解锁固件", speed: true)
            ],
            tftItems: [
                tft(title: "TFT v342", asset: Asset.f2zTFT,
                    sha: "65973f1858607d63f0a0f2e98580fcb1f835e1afc5280c5bcfcae788775acfc1",
                    size: 1791552, note: "F2z 110 Max 仪表固件")
            ]
        )
    ]

    static func profile(id: String) -> FirmwareProfile? {
        profiles.first { $0.id == id }
    }

    // MARK: - 读取与校验

    static func load(item: FirmwareItem) throws -> [UInt8] {
        guard let url = assetURL(name: item.assetName) else {
            throw FirmwareCatalogError.missingAsset(item.assetName)
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw FirmwareCatalogError.unreadable(item.assetName)
        }
        let actual = [UInt8](data).sha256Hex
        guard actual == item.sha256 else {
            throw FirmwareCatalogError.checksumMismatch(
                name: item.assetName,
                expected: item.sha256,
                actual: actual
            )
        }
        return [UInt8](data)
    }

    static func loadFirmware(at url: URL) throws -> [UInt8] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw FirmwareCatalogError.unreadable(url.lastPathComponent)
        }
        return [UInt8](data)
    }

    /// 离线校验：对 blueEncrypt 容器做一次 TEA 解密，确认容器结构完好。
    /// 局域网/写入流程不会使用解密结果，仅做完整性提示。
    static func verifyContainer(_ bytes: [UInt8], name: String) throws -> Int {
        do {
            return try NinebotTEA.decrypt(bytes).count
        } catch {
            throw FirmwareCatalogError.teaVerificationFailed("\(name)：\(error.localizedDescription)")
        }
    }

    private static func assetURL(name: String) -> URL? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let directories: [String?] = ["Firmware", "Resources/Firmware", nil]
        for directory in directories {
            if let url = Bundle.main.url(forResource: base, withExtension: ext, subdirectory: directory) {
                return url
            }
        }
        return Bundle.main.url(forResource: name, withExtension: nil)
    }

    // MARK: - 构造

    private static func dis(
        title: String,
        asset: String,
        sha: String,
        size: Int,
        note: String,
        rescue: Bool = false,
        speed: Bool = false,
        voltage: Bool = false
    ) -> FirmwareItem {
        FirmwareItem(
            id: asset,
            title: title,
            kind: .dis,
            assetName: asset,
            sha256: sha,
            expectedSize: size,
            note: note,
            isRescue: rescue,
            isSpeedVariant: speed,
            isVoltageVariant: voltage
        )
    }

    private static func tft(
        title: String,
        asset: String,
        sha: String,
        size: Int,
        note: String
    ) -> FirmwareItem {
        FirmwareItem(
            id: asset,
            title: title,
            kind: .tft,
            assetName: asset,
            sha256: sha,
            expectedSize: size,
            note: note,
            isRescue: false,
            isSpeedVariant: false,
            isVoltageVariant: false
        )
    }
}
