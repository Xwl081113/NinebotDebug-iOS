//
//  VehicleModelCatalog.swift
//  NinebotDebug
//
//  车型表：按车辆 SN / 广播名前四位匹配。新增车型只需要改 `entries`。
//

import Foundation

enum VehicleModelCatalog {

    struct Match: Equatable {
        let code: String
        let displayName: String
    }

    /// 手动维护区：代号 → 车型名称，同一代号可对应多个车型。
    private static let entries: [(code: String, name: String)] = [
        ("2PDE", "MzMIX 2025"),
        ("2PDA", "MzMAX 2025"),
        ("0WDA", "MzMIX 2024"),
        ("2PDD", "Mz110"),
        ("2VDA", "MMAX110 Mk2"),
        ("2PDA", "MMAX2 110P"),
        ("1RDA", "MMAX2 110P"),
        ("1RDF", "MMAX2 110P EVA"),
        ("N4DE", "Dz110P"),
        ("N4DI", "Dz110P Mk2"),
        ("1PDB", "Kz110"),
        ("0KDK", "F2z110 MAX"),
        ("0MDA", "Cz90"),
        ("26DA", "Fz1 60"),
        ("36DC", "Fz3 30"),
        ("36DB", "Fz3 110"),
        ("3QDB", "Fz5 110"),
        ("4LDA", "Mz3 30"),
        ("4LDB", "Mz3 30闪骑"),
        ("2HDC", "N3 70c")
    ]

    static func find(advertisedSerial: String?) -> Match? {
        let serial = normalize(advertisedSerial)
        guard serial.count >= 4 else { return nil }
        let prefix = String(serial.prefix(4))
        let matched = entries.filter { $0.code == prefix }
        guard !matched.isEmpty else { return nil }

        var names: [String] = []
        for item in matched where !names.contains(item.name) {
            names.append(item.name)
        }
        return Match(code: prefix, displayName: names.joined(separator: " / "))
    }

    static func scanLabel(advertisedSerial: String?) -> String? {
        guard let match = find(advertisedSerial: advertisedSerial) else { return nil }
        return "\(match.displayName) (\(match.code))"
    }

    static func isKnownSerial(_ advertisedSerial: String?) -> Bool {
        let serial = normalize(advertisedSerial)
        guard serial.count == 15 else { return false }
        let prefix = String(serial.prefix(4))
        return entries.contains { $0.code == prefix }
    }

    /// 根据代号自动建议的固件方案。
    static func suggestedProfileID(advertisedSerial: String?) -> String? {
        let serial = normalize(advertisedSerial)
        guard serial.count >= 4 else { return nil }
        switch String(serial.prefix(4)) {
        case "4LDA", "4LDB":
            return FirmwareCatalog.profileMZ3
        case "2PDE":
            return FirmwareCatalog.profileMZMIX25
        case "1RDA", "1RDF":
            return FirmwareCatalog.profileMMAX2
        case "0KDK":
            return FirmwareCatalog.profileF2Z110MAX
        default:
            return nil
        }
    }

    private static func normalize(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}
