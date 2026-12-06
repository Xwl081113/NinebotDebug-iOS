//
//  AppModel.swift
//  NinebotDebug
//
//  状态机、写入流程与两次确认、日志、进度与剩余时间估算。
//

import Foundation
import SwiftUI

struct ScanHit: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var lastSeen: Date
    var modelLabel: String?
    var suggestedProfileID: String?

    var serialCandidate: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let timestamp: Date
    let text: String
}

struct OTAState: Equatable {
    var fileName: String
    var kind: FirmwareItem.Kind
    var stage: String
    var percent: Int
    var packetIndex: Int
    var packetCount: Int
    var startedAt: Date
    var lastPacketAt: Date?
    var lastPacketIndex: Int
    var smoothedMSPerPacket: Double?
    var isFinished: Bool
    var failure: String?

    var estimatedRemaining: TimeInterval? {
        guard let smoothedMSPerPacket, packetCount > 0, packetIndex > 0 else { return nil }
        let remaining = max(0, packetCount - packetIndex)
        return smoothedMSPerPacket * Double(remaining) / 1000
    }
}

struct CustomFirmware: Equatable {
    let fileName: String
    let bytes: [UInt8]
    let sha256: String

    var byteCount: Int { bytes.count }
}

struct PendingWrite: Identifiable {
    let id = UUID()
    let kind: FirmwareItem.Kind
    let title: String
    let fileName: String
    let byteCount: Int
    let sha256: String
    let isCustom: Bool
    let item: FirmwareItem?
    let custom: CustomFirmware?
}

struct Dialog: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String?
    let isDestructive: Bool
    let onConfirm: (() -> Void)?
}

final class AppModel: ObservableObject {

    enum ConnectionState: Equatable {
        case idle
        case scanning
        case connecting
        case identifying
        case ready
        case authenticating
        case authenticated
        case disconnected(String)

        var label: String {
            switch self {
            case .idle: return "未连接"
            case .scanning: return "扫描中"
            case .connecting: return "连接中"
            case .identifying: return "识别车辆"
            case .ready: return "已连接 · 待认证"
            case .authenticating: return "认证中"
            case .authenticated: return "已认证"
            case .disconnected: return "已断开"
            }
        }

        var color: Color {
            switch self {
            case .idle, .disconnected: return Theme.secondaryText
            case .scanning, .connecting, .identifying, .authenticating: return Theme.warning
            case .ready: return Theme.accent
            case .authenticated: return Theme.success
            }
        }
    }

    // MARK: - 对外状态

    @Published var scanHits: [ScanHit] = []
    @Published var isScanning = false
    @Published var connectionState: ConnectionState = .idle
    @Published var statusText = "等待扫描车辆广播"
    @Published var logs: [LogLine] = []

    @Published var identity: VehicleBLEClient.Identity?
    @Published var isAuthenticated = false
    @Published var hasSavedKey = false
    @Published var hasKeyInStore = false

    @Published var selectedProfileID = FirmwareCatalog.profileMZMIXUntested
    @Published var selectedDISItem: FirmwareItem?
    @Published var selectedTFTItem: FirmwareItem?
    @Published var customDIS: CustomFirmware?
    @Published var customTFT: CustomFirmware?

    @Published var ota: OTAState?
    @Published var isWriting = false
    @Published var isBusy = false

    @Published var dialog: Dialog?
    @Published var showDisclaimer = true

    // MARK: - 依赖

    let client: VehicleBLEClient
    private let keyStore = PairingKeyStore()
    private var connectedDeviceID: UUID?
    private var reachableDeviceID: UUID?
    private var pendingWrite: PendingWrite?

    private static let logLimit = 400

    init() {
        client = VehicleBLEClient()
        client.delegate = self
        selectedDISItem = currentProfile.disItems.first
        selectedTFTItem = currentProfile.tftItems.first
        log("App 启动，等待连接车辆")
    }

    // MARK: - 派生数据

    var currentProfile: FirmwareProfile {
        FirmwareCatalog.profile(id: selectedProfileID) ?? FirmwareCatalog.profiles[0]
    }

    var profileOptions: [FirmwareProfile] { FirmwareCatalog.profiles }

    var vehicleModelLabel: String {
        if let identity = self.identity,
           let match = VehicleModelCatalog.find(advertisedSerial: identity.serial) {
            return "\(match.displayName) (\(match.code))"
        }
        if let hit = scanHits.first(where: { $0.id == reachableDeviceID }), let label = hit.modelLabel {
            return label
        }
        return "未知车型"
    }

    var maskedSerial: String {
        guard let identity = self.identity else { return "—" }
        return "****" + String(identity.serial.suffix(4))
    }

    var voltageSourceNote: String { currentProfile.voltageSource }

    // MARK: - 扫描

    func startScan() {
        guard !isScanning, !isWriting else { return }
        do {
            try client.startScan()
            isScanning = true
            connectionState = .scanning
            scanHits.removeAll()
            log("开始扫描（无服务过滤）")
        } catch {
            presentError("无法开始扫描", error.localizedDescription)
        }
    }

    func stopScan() {
        client.stopScan()
        isScanning = false
        if case .scanning = connectionState { connectionState = .idle }
    }

    func connect(_ hit: ScanHit) {
        guard !isWriting else { return }
        stopScan()
        connectionState = .connecting
        statusText = "正在连接 \(hit.name)…"
        reachableDeviceID = hit.id
        connectedDeviceID = hit.id
        hasKeyInStore = keyStore.hasKey(deviceID: hit.id)
        log("准备连接 \(hit.name)，本地密钥=\(hasKeyInStore ? "有" : "无")")
        do {
            try client.connect(peripheralID: hit.id, advertisedName: hit.name)
        } catch {
            presentError("连接失败", error.localizedDescription)
            connectionState = .disconnected("连接失败")
        }
    }

    // MARK: - 认证

    func pairOrLogin() {
        guard !isWriting, !isBusy else { return }
        guard connectedDeviceID != nil else {
            presentError("尚未连接车辆", "请先在扫描列表里选择车辆广播。")
            return
        }
        if hasKeyInStore || hasSavedKey {
            loginWithSavedKey()
        } else {
            pairVehicle()
        }
    }

    func loginWithSavedKey() {
        guard let deviceID = connectedDeviceID, let key = keyStore.load(deviceID: deviceID) else {
            presentError("没有保存的密钥", "本机没有这台车的配对密钥，请使用临时配对。")
            return
        }
        runAsync(status: "正在认证…") { [weak self] in
            guard let self else { return }
            try self.client.login(key16: key)
        }
    }

    private func pairVehicle() {
        guard let deviceID = connectedDeviceID else { return }
        runAsync(status: "正在准备临时配对，请留意车辆仪表/按键提示…") { [weak self] in
            guard let self else { return }
            let key = try self.client.pair()
            try self.keyStore.save(deviceID: deviceID, key16: key)
            self.onMain { [weak self] in
                self?.hasKeyInStore = true
                self?.hasSavedKey = true
            }
        }
    }

    func disconnect() {
        client.disconnect(reason: "用户主动断开")
    }

    // MARK: - 固件选择

    func selectProfile(_ id: String) {
        guard !isWriting else { return }
        selectedProfileID = id
        selectedDISItem = currentProfile.disItems.first
        selectedTFTItem = currentProfile.tftItems.first
        customDIS = nil
        customTFT = nil
        log("切换固件方案：\(id)")
    }

    func selectDIS(_ item: FirmwareItem?) {
        selectedDISItem = item
        customDIS = nil
    }

    func selectTFT(_ item: FirmwareItem?) {
        selectedTFTItem = item
        customTFT = nil
    }

    func importFirmware(url: URL, kind: FirmwareItem.Kind) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let bytes = try FirmwareCatalog.loadFirmware(at: url)
            let fingerprint = CustomFirmware(
                fileName: url.lastPathComponent,
                bytes: bytes,
                sha256: bytes.sha256Hex
            )
            if kind == .dis {
                customDIS = fingerprint
                selectedDISItem = nil
            } else {
                customTFT = fingerprint
                selectedTFTItem = nil
            }
            log("载入自定义 \(kind.rawValue) 固件：\(url.lastPathComponent)，\(bytes.count) 字节，SHA-256=\(fingerprint.sha256)")
        } catch {
            presentError("读取固件失败", error.localizedDescription)
        }
    }

    // MARK: - 写入：两次确认

    func requestWrite(item: FirmwareItem) {
        guard prepareForWrite() else { return }
        let target = PendingWrite(
            kind: item.kind,
            title: item.title,
            fileName: item.assetName,
            byteCount: item.expectedSize,
            sha256: item.sha256,
            isCustom: false,
            item: item,
            custom: nil
        )
        beginConfirmation(target)
    }

    func requestWriteCustom(kind: FirmwareItem.Kind) {
        guard prepareForWrite() else { return }
        let custom = kind == .dis ? customDIS : customTFT
        guard let custom else {
            presentError("没有自定义固件", "请先通过文件选择器载入 \(kind.rawValue) 固件。")
            return
        }
        let target = PendingWrite(
            kind: kind,
            title: "自定义 \(kind.rawValue) 固件",
            fileName: custom.fileName,
            byteCount: custom.byteCount,
            sha256: custom.sha256,
            isCustom: true,
            item: nil,
            custom: custom
        )
        beginConfirmation(target)
    }

    private func prepareForWrite() -> Bool {
        guard !isWriting else { return false }
        guard isAuthenticated else {
            presentError("尚未认证", "写入前必须先完成 Encryption2 认证。")
            return false
        }
        return true
    }

    private func beginConfirmation(_ target: PendingWrite) {
        pendingWrite = target
        dialog = Dialog(
            title: "第一次确认 · 写入 \(target.kind.rawValue) 固件",
            message: """
            \(target.title)
            文件：\(target.fileName)
            大小：\(target.byteCount) 字节

            刷写固件存在变砖、仪表无响应、车辆无法骑行等风险，操作前请确认电量充足、手机与车辆保持贴近，过程中不要离开或切换 App。
            """,
            confirmTitle: "继续",
            isDestructive: false,
            onConfirm: { [weak self] in self?.askSecondConfirmation() }
        )
    }

    private func askSecondConfirmation() {
        guard let target = pendingWrite else { return }
        let modelLabelText = vehicleModelLabel
        let profileText = currentProfile.displayName
        let second = Dialog(
            title: "第二次确认 · 最终校验",
            message: """
            车型：\(modelLabelText)
            方案：\(profileText)
            目标：\(target.kind.rawValue)
            文件：\(target.fileName)
            SHA-256：\(target.sha256.prefix(24))…
            \(target.isCustom ? "来源：用户自定义文件（未在内置白名单中）" : "来源：内置固件白名单")

            确认后立即开始 IAP 写入，中途断电或断连可能需要救援固件。
            """,
            confirmTitle: "确认写入",
            isDestructive: true,
            onConfirm: { [weak self] in
                guard let self, let pending = self.pendingWrite else { return }
                self.pendingWrite = nil
                self.performWrite(pending)
            }
        )
        // 上一个 Alert 正在收起，延后一点再弹出第二次确认，避免被系统丢弃。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.dialog = second
        }
    }

    func dismissDialog() {
        dialog = nil
        if !isWriting { pendingWrite = nil }
    }

    // MARK: - 执行写入

    private func performWrite(_ target: PendingWrite) {
        let firmware: [UInt8]
        do {
            if let custom = target.custom {
                firmware = custom.bytes
            } else if let item = target.item {
                firmware = try FirmwareCatalog.load(item: item)
            } else {
                throw FirmwareCatalogError.missingAsset(target.fileName)
            }
        } catch {
            presentError("固件不可用", error.localizedDescription)
            return
        }

        isWriting = true
        isBusy = true
        ota = OTAState(
            fileName: target.fileName,
            kind: target.kind,
            stage: "准备写入…",
            percent: 0,
            packetIndex: 0,
            packetCount: max(1, (firmware.count + 127) / 128),
            startedAt: Date(),
            lastPacketAt: nil,
            lastPacketIndex: 0,
            smoothedMSPerPacket: nil,
            isFinished: false,
            failure: nil
        )
        statusText = "正在写入 \(target.kind.rawValue) 固件…"
        log("开始写入 \(target.fileName)（\(firmware.count) 字节）")

        let client = self.client
        let kind = target.kind
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let handler: (VehicleBLEClient.OTAUpdate) -> Void = { update in
                    DispatchQueue.main.async {
                        self?.apply(update)
                    }
                }
                switch kind {
                case .dis:
                    try client.startDISOTA(firmware: firmware, progress: handler)
                case .tft:
                    try client.startTFTOTA(firmware: firmware, progress: handler)
                }
                DispatchQueue.main.async {
                    self?.finishWrite(error: nil)
                }
            } catch {
                DispatchQueue.main.async {
                    self?.finishWrite(error: error)
                }
            }
        }
    }

    private func apply(_ update: VehicleBLEClient.OTAUpdate) {
        guard var state = ota else { return }
        let now = Date()
        if update.packetIndex != state.lastPacketIndex {
            if let lastAt = state.lastPacketAt, update.packetIndex > state.lastPacketIndex {
                let delta = now.timeIntervalSince(lastAt) * 1000
                let packets = Double(update.packetIndex - state.lastPacketIndex)
                let sample = delta / max(packets, 1)
                if let smoothed = state.smoothedMSPerPacket {
                    state.smoothedMSPerPacket = smoothed * 0.8 + sample * 0.2
                } else {
                    state.smoothedMSPerPacket = sample
                }
            }
            state.lastPacketAt = now
            state.lastPacketIndex = update.packetIndex
        }
        state.stage = update.stage
        state.percent = min(max(update.percent, 0), 100)
        state.packetIndex = update.packetIndex
        if update.packetCount > 0 { state.packetCount = update.packetCount }
        state.isFinished = update.percent >= 100
        ota = state
        statusText = update.stage
    }

    private func finishWrite(error: Error?) {
        isWriting = false
        isBusy = false
        if var state = ota {
            if let error {
                state.failure = error.localizedDescription
                state.isFinished = false
            } else {
                state.percent = 100
                state.isFinished = true
            }
            ota = state
        }
        if let error {
            statusText = "写入失败"
            log("写入失败：\(error.localizedDescription)")
            presentError("写入失败", error.localizedDescription)
        } else {
            statusText = "写入完成；若蓝牙断开，等待仪表重启"
            log("写入完成")
        }
    }

    // MARK: - 灯条颜色与诊断（预留）

    func setHandleColor(rgb1: [UInt8], rgb2: [UInt8]) {
        guard isAuthenticated, !isWriting, !isBusy else { return }
        runAsync(status: "正在写入灯条颜色…") { [weak self] in
            try self?.client.setHandleRGB(rgb1: rgb1, rgb2: rgb2)
        }
    }

    // MARK: - 工具

    /// 所有 UI 状态变更都收敛到主线程。
    func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func runAsync(status: String, operation: @escaping () throws -> Void) {
        isBusy = true
        statusText = status
        log(status)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try operation()
                DispatchQueue.main.async {
                    self?.isBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.isBusy = false
                    self?.presentError("操作失败", error.localizedDescription)
                }
            }
        }
    }

    func log(_ text: String) {
        let line = LogLine(timestamp: Date(), text: text)
        logs.append(line)
        if logs.count > Self.logLimit {
            logs.removeFirst(logs.count - Self.logLimit)
        }
    }

    func presentError(_ title: String, _ message: String) {
        dialog = Dialog(
            title: title,
            message: message,
            confirmTitle: nil,
            isDestructive: false,
            onConfirm: nil
        )
    }

    func clearLogs() {
        logs.removeAll()
    }

    func copyLogs() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return logs.map { "[\(formatter.string(from: $0.timestamp))] \($0.text)" }.joined(separator: "\n")
    }
}

// MARK: - VehicleBLEClientDelegate

extension AppModel: VehicleBLEClientDelegate {

    func client(_ client: VehicleBLEClient, didUpdateStatus message: String) {
        onMain { [weak self] in
            guard let self else { return }
            self.statusText = message
            self.log(message)
        }
    }

    func client(_ client: VehicleBLEClient, didLog message: String) {
        onMain { [weak self] in
            self?.log(message)
        }
    }

    func client(
        _ client: VehicleBLEClient,
        didDiscover peripheralID: UUID,
        name: String,
        rssi: Int
    ) {
        let label = VehicleModelCatalog.scanLabel(advertisedSerial: name)
        let suggestion = VehicleModelCatalog.suggestedProfileID(advertisedSerial: name)
        onMain { [weak self] in
            guard let self else { return }
            if let index = self.scanHits.firstIndex(where: { $0.id == peripheralID }) {
                self.scanHits[index].name = name
                self.scanHits[index].rssi = rssi
                self.scanHits[index].lastSeen = Date()
                self.scanHits[index].modelLabel = label
                self.scanHits[index].suggestedProfileID = suggestion
            } else {
                self.scanHits.append(ScanHit(
                    id: peripheralID,
                    name: name,
                    rssi: rssi,
                    lastSeen: Date(),
                    modelLabel: label,
                    suggestedProfileID: suggestion
                ))
            }
        }
    }

    func client(_ client: VehicleBLEClient, didIdentify identity: VehicleBLEClient.Identity) {
        onMain { [weak self] in
            guard let self else { return }
            self.identity = identity
            self.hasSavedKey = identity.savedKey
            self.connectionState = .ready
            self.statusText = "已识别车辆 \(identity.serial)，车型 \(self.vehicleModelLabel)"
            self.log("车辆序列号=\(identity.serial)，车型=\(self.vehicleModelLabel)，已保存密码=\(identity.savedKey)")
            self.applySuggestedProfile(serial: identity.serial)
            if let deviceID = self.connectedDeviceID, self.keyStore.hasKey(deviceID: deviceID) {
                self.hasKeyInStore = true
                self.statusText = "已识别车辆，正在用本机密钥认证…"
                self.loginWithSavedKey()
            } else {
                self.statusText = "已识别车辆；本机没有配对密钥，请临时配对"
            }
        }
    }

    func clientDidAuthenticate(_ client: VehicleBLEClient) {
        onMain { [weak self] in
            guard let self else { return }
            self.isAuthenticated = true
            self.connectionState = .authenticated
            self.statusText = "Encryption2 认证完成，可以写入固件"
            self.log("认证成功")
        }
    }

    func client(_ client: VehicleBLEClient, didDisconnect reason: String) {
        onMain { [weak self] in
            guard let self else { return }
            self.isAuthenticated = false
            self.isBusy = false
            self.connectionState = .disconnected(reason)
            self.statusText = reason
            self.log("断开连接：\(reason)")
        }
    }

    private func applySuggestedProfile(serial: String) {
        guard let suggestion = VehicleModelCatalog.suggestedProfileID(advertisedSerial: serial),
              suggestion != selectedProfileID else { return }
        selectProfile(suggestion)
        log("按 SN 前四位自动切换方案：\(suggestion)")
    }
}
