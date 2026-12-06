//
//  VehicleBLEClient.swift
//  NinebotDebug
//
//  CoreBluetooth 客户端：扫描、GATT 连接、Encryption2 握手、DIS/TFT IAP 写入。
//  所有对外方法都是同步阻塞调用，必须放在后台队列执行，回调会切回主队列抛给 AppModel。
//

import Foundation
import CoreBluetooth

protocol VehicleBLEClientDelegate: AnyObject {
    func client(_ client: VehicleBLEClient, didUpdateStatus message: String)
    func client(_ client: VehicleBLEClient, didLog message: String)
    func client(_ client: VehicleBLEClient, didDiscover peripheralID: UUID, name: String, rssi: Int)
    func client(_ client: VehicleBLEClient, didIdentify identity: VehicleBLEClient.Identity)
    func clientDidAuthenticate(_ client: VehicleBLEClient)
    func client(_ client: VehicleBLEClient, didDisconnect reason: String)
}

final class VehicleBLEClient: NSObject {

    // MARK: - 数据类型

    struct Identity {
        let savedKey: Bool
        let authParameter: [UInt8]
        let serialBytes: [UInt8]
        let serial: String
    }

    struct OTAUpdate {
        let stage: String
        let percent: Int
        let packetIndex: Int
        let packetCount: Int
    }

    enum ClientError: LocalizedError {
        case notConnected
        case busy
        case timeout(String)
        case macMismatch
        case lengthMismatch
        case invalidFrame
        case writeFailed(String)
        case rejected(String, UInt8)
        case missingService
        case missingCharacteristic
        case bluetoothUnavailable(String)
        case noPeripheral(UUID)
        case mtuTooSmall(Int, Int)
        case resumeIndexInvalid(String)

        var errorDescription: String? {
            switch self {
            case .notConnected:
                return "蓝牙写入通道不可用"
            case .busy:
                return "上一条 BLE 请求尚未完成"
            case .timeout(let stage):
                return "\(stage)：车辆响应超时，连接已停止以确保状态确定"
            case .macMismatch:
                return "车辆响应 MAC 校验失败"
            case .lengthMismatch:
                return "车辆响应长度字段不一致"
            case .invalidFrame:
                return "收到无效的 Ninebot 帧"
            case .writeFailed(let message):
                return "蓝牙写入失败：\(message)"
            case .rejected(let stage, let status):
                return "\(stage) 被设备拒绝，status=\(status)"
            case .missingService:
                return "该设备没有官方 Ninebot GATT 服务；可能是选错 BLE 设备，未发送握手"
            case .missingCharacteristic:
                return "Ninebot GATT 服务存在，但没有预期的写入/通知特征"
            case .bluetoothUnavailable(let message):
                return message
            case .noPeripheral(let id):
                return "扫描列表里已经没有该设备：\(id.uuidString)"
            case .mtuTooSmall(let needed, let actual):
                return "当前连接 MTU 不足：需要 \(needed) 字节，实际 \(actual) 字节"
            case .resumeIndexInvalid(let message):
                return message
            }
        }
    }

    // MARK: - 常量

    private static let serviceNordic = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let txNordic = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let rxNordic = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let serviceNinebot = CBUUID(string: "6E400001-0000-0000-006E-696E65626F74")
    private static let txNinebot = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    private static let rxNinebot = CBUUID(string: "6E400003-0000-0000-006E-696E65626F74")

    private static let disBoardID: UInt8 = 0x01
    private static let tftBoardID: UInt8 = 0x23
    private static let protocol2BTID: UInt8 = 0x3E
    private static let cmdIAPBegin: UInt8 = 7
    private static let cmdIAPWrite: UInt8 = 8
    private static let cmdIAPCRC: UInt8 = 9
    private static let cmdIAPReset: UInt8 = 10
    private static let cmdWriteNR: UInt8 = 3
    private static let disHandleRGB1Index: UInt8 = 142
    private static let disHandleRGB2Index: UInt8 = 157
    private static let iapPacketLength = 128

    private static let disBeginTimeout: TimeInterval = 3
    private static let disWriteTimeout: TimeInterval = 5
    private static let disCRCTimeout: TimeInterval = 5
    private static let tftBeginTimeout: TimeInterval = 5
    private static let tftWriteTimeout: TimeInterval = 5
    private static let tftCRCTimeout: TimeInterval = 5
    private static let tftPacketInterval: TimeInterval = 0.01
    private static let resetSettle: TimeInterval = 1.5
    private static let handleRGBInterval: TimeInterval = 0.12

    // MARK: - 属性

    weak var delegate: VehicleBLEClientDelegate?

    private let centralQueue = DispatchQueue(label: "com.ninebotdebug.central")
    private let stateLock = NSLock()
    private var central: CBCentralManager!

    private var peripheralCache: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var rxCharacteristic: CBCharacteristic?
    private var encryption: NinebotEncryption2?
    private var pendingRequest: PendingRequest?
    private var receiveBuffer: [UInt8] = []
    private var writeInFlight = false
    private var authenticated = false
    private var savedKeyFlag = false
    private var authParameterBytes: [UInt8]?
    private var serialBytes: [UInt8] = []
    private var serial = ""
    private var deviceName = ""
    private var counter = 2
    private var highestReceived = -1
    private var scanning = false
    private var otaInProgress = false

    private let writeSemaphoreGuard = NSLock()
    private var currentWriteWaiter: DispatchSemaphore?
    private var lastWriteError: Error?

    // MARK: - 生命周期

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: centralQueue)
    }

    var isAuthenticated: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return authenticated
    }

    var isOTAInProgress: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return otaInProgress
    }

    var hasSavedKey: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return savedKeyFlag
    }

    var maskedSerial: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard serial.count >= 4 else { return "****" }
        return "****" + String(serial.suffix(4))
    }

    var currentSerial: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return serial
    }

    var currentDeviceName: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return deviceName
    }

    // MARK: - 扫描

    func startScan(allowDuplicates: Bool = true) throws {
        stateLock.lock()
        let state = central.state
        stateLock.unlock()
        if state == .unknown || state == .resetting {
            // 首次启动时 CoreBluetooth 需要一点时间才进入 poweredOn，稍后重试。
            centralQueue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                do {
                    try self.startScan(allowDuplicates: allowDuplicates)
                } catch {
                    self.reportStatus(error.localizedDescription)
                }
            }
            reportStatus("等待蓝牙就绪…")
            return
        }
        if state != .poweredOn {
            throw ClientError.bluetoothUnavailable("蓝牙不可用（\(Self.describe(state))），请打开系统蓝牙并允许 App 使用蓝牙")
        }
        stateLock.lock()
        scanning = true
        peripheralCache.removeAll()
        stateLock.unlock()
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicates]
        )
        reportStatus("正在扫描车辆广播…")
    }

    func stopScan() {
        stateLock.lock()
        let wasScanning = scanning
        scanning = false
        stateLock.unlock()
        if wasScanning {
            central.stopScan()
        }
    }

    func connect(peripheralID: UUID, advertisedName: String) throws {
        stateLock.lock()
        let cached = peripheralCache[peripheralID]
        stateLock.unlock()
        guard let cached else { throw ClientError.noPeripheral(peripheralID) }
        try connect(cached, advertisedName: advertisedName)
    }

    func connect(_ target: CBPeripheral, advertisedName: String) throws {
        resetState()
        let name = advertisedName.isEmpty ? (target.name ?? "") : advertisedName
        stateLock.lock()
        deviceName = name
        peripheral = target
        stateLock.unlock()
        guard !name.isEmpty else {
            throw ClientError.writeFailed("蓝牙广播名称不可用，无法派生 Encryption2 初始密钥")
        }
        reportLog("selected_device_name=\(name) id=\(target.identifier.uuidString.prefix(8))")
        reportStatus("正在建立 GATT 连接…")
        stopScan()
        target.delegate = self
        central.connect(target, options: nil)
    }

    // MARK: - 握手

    func precomm() throws -> Identity {
        let response = try sendAndWait(
            plain: try Self.hexBytes("5AA5003E045B00"),
            isInitial: true,
            timeout: 6,
            stage: "身份读取"
        ) { frame in
            frame.count >= 37 && frame[3] == 0x04 && frame[5] == 0x5B
        }

        let hasKey = response[6] != 0
        let auth = Array(response[7..<23])
        let serialBytes = Array(response[23..<37])
        let serialText = serialBytes.asciiString
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard serialText.count == 14,
              serialText.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw ClientError.writeFailed("车辆未返回有效的 14 字节序列号")
        }

        stateLock.lock()
        savedKeyFlag = hasKey
        authParameterBytes = auth
        self.serialBytes = serialBytes
        serial = serialText
        stateLock.unlock()

        let identity = Identity(
            savedKey: hasKey,
            authParameter: auth,
            serialBytes: serialBytes,
            serial: serialText
        )
        reportIdentity(identity)
        return identity
    }

    func login(key16: [UInt8]) throws {
        let identity = try precomm()
        try login(identity: identity, key16: key16)
    }

    func login(identity: Identity, key16: [UInt8]) throws {
        guard identity.savedKey else {
            throw ClientError.writeFailed("车辆没有已保存的 BLE 密码，请先临时配对")
        }
        reportStatus("正在使用本机保存的密钥认证…")
        guard let encryption else {
            throw ClientError.notConnected
        }
        try encryption.establish(password16: key16, auth16: identity.authParameter)
        stateLock.lock()
        counter = 2
        highestReceived = -1
        stateLock.unlock()
        try authenticate(serialBytes: identity.serialBytes)
    }

    /// 临时配对：广播名派生临时密码 → 三次认证 → 车辆按键确认 → 重新认证。
    /// 返回车辆认可的 16 字节密钥，调用方负责写入 Keychain。
    func pair() throws -> [UInt8] {
        let secret = NinebotEncryption2.randomBytes(32)
        var secretKey = Array(secret.prefix(16))
        defer {
            for index in 0..<secretKey.count { secretKey[index] = 0 }
        }

        reportStatus("正在准备临时配对…")
        let identity = try precomm()
        guard let encryption else { throw ClientError.notConnected }
        try encryption.establish(password16: secretKey, auth16: identity.authParameter)
        stateLock.lock()
        counter = 2
        highestReceived = -1
        stateLock.unlock()

        for _ in 0..<3 {
            try writeEncryptedNoWait(
                plain: try Self.hexBytes("5AA50E3E045D00") + identity.serialBytes
            )
            Thread.sleep(forTimeInterval: 0.51)
        }
        reportStatus("配对校验已发送，正在等待车辆确认…")

        try encryption.establishPairing(auth16: identity.authParameter)
        stateLock.lock()
        highestReceived = -1
        stateLock.unlock()

        let response = try sendAndWait(
            plain: try Self.hexBytes("5AA5203E045C00") + secret,
            isInitial: false,
            timeout: 60,
            stage: "临时配对"
        ) { frame in
            frame.count >= 7 && frame[3] == 0x04 && frame[5] == 0x5C && frame[6] != 0
        } interim: { frame in
            if frame[6] == 0 {
                self.reportStatus("请在车辆按键上确认配对，最多等待 60 秒…")
            }
        }

        guard response[6] == 1 else {
            throw ClientError.writeFailed("车辆拒绝临时配对")
        }
        reportStatus("车辆已确认配对，正在重新认证…")
        try encryption.establish(password16: secretKey, auth16: identity.authParameter)
        try authenticate(serialBytes: identity.serialBytes)
        return secretKey
    }

    private func authenticate(serialBytes: [UInt8]) throws {
        let response = try sendAndWait(
            plain: try Self.hexBytes("5AA50E3E045D00") + serialBytes,
            isInitial: false,
            timeout: 6,
            stage: "认证"
        ) { frame in
            frame.count >= 7 && frame[3] == 0x04 && frame[5] == 0x5D
        }
        guard response[6] == 1 else {
            throw ClientError.writeFailed("车辆拒绝认证")
        }
        stateLock.lock()
        authenticated = true
        stateLock.unlock()
        reportStatus("Encryption2 认证完成")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.clientDidAuthenticate(self)
        }
    }

    // MARK: - 诊断

    func setHandleRGB(rgb1: [UInt8], rgb2: [UInt8]) throws {
        guard isAuthenticated else {
            throw ClientError.writeFailed("车辆尚未完成 Encryption2 认证")
        }
        guard rgb1.count == 4, rgb2.count == 4 else {
            throw ClientError.writeFailed("灯条颜色必须为 4 字节 RGBA/RGBW 数据")
        }
        guard !isOTAInProgress else {
            throw ClientError.writeFailed("已有 OTA 或诊断操作正在执行")
        }
        stateLock.lock()
        otaInProgress = true
        stateLock.unlock()
        defer {
            stateLock.lock()
            otaInProgress = false
            stateLock.unlock()
        }

        try writeEncryptedNoWait(
            plain: Self.boardPlainFrame(
                boardID: Self.disBoardID,
                command: Self.cmdWriteNR,
                index: Self.disHandleRGB1Index,
                data: rgb1
            )
        )
        Thread.sleep(forTimeInterval: Self.handleRGBInterval)
        try writeEncryptedNoWait(
            plain: Self.boardPlainFrame(
                boardID: Self.disBoardID,
                command: Self.cmdWriteNR,
                index: Self.disHandleRGB2Index,
                data: rgb2
            )
        )
    }

    // MARK: - OTA

    func startDISOTA(firmware: [UInt8], progress: @escaping (OTAUpdate) -> Void) throws {
        guard isAuthenticated else {
            throw ClientError.writeFailed("车辆尚未完成 Encryption2 认证")
        }
        guard !firmware.isEmpty else {
            throw ClientError.writeFailed("DIS 固件为空")
        }
        guard !isOTAInProgress else {
            throw ClientError.writeFailed("已有 OTA 或诊断操作正在执行")
        }
        stateLock.lock()
        otaInProgress = true
        stateLock.unlock()
        defer {
            stateLock.lock()
            otaInProgress = false
            stateLock.unlock()
        }
        try runDISOTA(firmware: firmware, progress: progress)
    }

    func startTFTOTA(firmware: [UInt8], progress: @escaping (OTAUpdate) -> Void) throws {
        guard isAuthenticated else {
            throw ClientError.writeFailed("车辆尚未完成 Encryption2 认证")
        }
        guard !firmware.isEmpty else {
            throw ClientError.writeFailed("TFT 固件为空")
        }
        guard !isOTAInProgress else {
            throw ClientError.writeFailed("已有固件操作正在执行")
        }
        stateLock.lock()
        otaInProgress = true
        stateLock.unlock()
        defer {
            stateLock.lock()
            otaInProgress = false
            stateLock.unlock()
        }
        try runTFTOTA(firmware: firmware, progress: progress)
    }

    private func runDISOTA(firmware: [UInt8], progress: @escaping (OTAUpdate) -> Void) throws {
        let crc = firmware.iapChecksum32
        let packetCount = (firmware.count + Self.iapPacketLength - 1) / Self.iapPacketLength
        progress(OTAUpdate(
            stage: "DIS OTA：trans_mode=1，IAP BEGIN，size=\(firmware.count)，packets=\(packetCount)",
            percent: 0,
            packetIndex: 0,
            packetCount: packetCount
        ))

        let beginPayload = [UInt8].uint32LEBytes(UInt32(firmware.count))
        let beginResponse = try sendBoardIAPAndWait(
            boardID: Self.disBoardID,
            command: Self.cmdIAPBegin,
            index: 0,
            data: beginPayload,
            timeout: Self.disBeginTimeout,
            stage: "DIS IAP BEGIN",
            minimumAckIndex: -1
        )
        try Self.requireIAPSuccess(beginResponse, stage: "DIS IAP BEGIN")

        var retryCount = 0
        var packetIndex = 0
        while packetIndex < packetCount {
            let offset = packetIndex * Self.iapPacketLength
            let length = min(Self.iapPacketLength, firmware.count - offset)
            let chunk = Array(firmware[offset..<(offset + length)]).paddedPacket(Self.iapPacketLength)

            let response = try sendBoardIAPAndWait(
                boardID: Self.disBoardID,
                command: Self.cmdIAPWrite,
                index: UInt8(packetIndex & 0xFF),
                data: chunk,
                timeout: Self.disWriteTimeout,
                stage: "DIS IAP WRITE \(packetIndex)",
                minimumAckIndex: -1
            )
            let status = response[6]
            if status == 5 && retryCount < 3 {
                retryCount += 1
                progress(OTAUpdate(
                    stage: "DIS 请求重传，第 \(packetIndex + 1) 包，重试 \(retryCount)/3",
                    percent: min(99, packetIndex * 100 / packetCount),
                    packetIndex: packetIndex,
                    packetCount: packetCount
                ))
                continue
            }
            guard status == 0 else {
                throw ClientError.rejected("DIS IAP WRITE", status)
            }

            retryCount = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            progress(OTAUpdate(
                stage: "DIS 分包中 \(packetIndex)/\(packetCount)",
                percent: percent,
                packetIndex: packetIndex,
                packetCount: packetCount
            ))
        }

        progress(OTAUpdate(
            stage: String(format: "DIS 分包完成，发送 IAP CRC 0x%08X", crc),
            percent: 99,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
        let crcResponse = try sendBoardIAPAndWait(
            boardID: Self.disBoardID,
            command: Self.cmdIAPCRC,
            index: 0,
            data: [UInt8].uint32LEBytes(crc),
            timeout: Self.disCRCTimeout,
            stage: "DIS IAP CRC",
            minimumAckIndex: -1
        )
        try Self.requireIAPSuccess(crcResponse, stage: "DIS IAP CRC")

        progress(OTAUpdate(
            stage: "DIS IAP CRC 成功，发送 IAP RESET",
            percent: 99,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
        try writeEncryptedNoWait(
            plain: Self.boardPlainFrame(
                boardID: Self.disBoardID,
                command: Self.cmdIAPReset,
                index: 0,
                data: []
            )
        )
        Thread.sleep(forTimeInterval: Self.resetSettle)
        progress(OTAUpdate(
            stage: "DIS OTA 完成；若蓝牙断开，等待仪表重启",
            percent: 100,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
    }

    private func runTFTOTA(firmware: [UInt8], progress: @escaping (OTAUpdate) -> Void) throws {
        let firmwareMD5 = firmware.md5Digest
        let crc = firmware.iapChecksum32
        var beginPayload = [UInt8].uint32LEBytes(UInt32(firmware.count))
        beginPayload.append(contentsOf: firmwareMD5)

        progress(OTAUpdate(
            stage: "TFT OTA：trans_mode=5，IAP BEGIN，size=\(firmware.count)",
            percent: 0,
            packetIndex: 0,
            packetCount: 0
        ))
        let beginResponse = try sendBoardIAPAndWait(
            boardID: Self.tftBoardID,
            command: Self.cmdIAPBegin,
            index: 0,
            data: beginPayload,
            timeout: Self.tftBeginTimeout,
            stage: "TFT IAP BEGIN",
            minimumAckIndex: -1
        )
        try Self.requireIAPSuccess(beginResponse, stage: "TFT IAP BEGIN")

        let beginData = Self.iapPayload(beginResponse)
        let newProtocol = beginData.count >= 3
        let responsePacketCount = newProtocol ? Int(beginData.uint16LE(at: 1)) : 0
        var resumeIndex = 0
        if newProtocol, beginData.count >= 7, beginData[6] & 0x80 == 0 {
            resumeIndex = Int(beginData.uint32LE(at: 3))
        }

        let packetCount = (firmware.count + Self.iapPacketLength - 1) / Self.iapPacketLength
        var packetIndex = resumeIndex > 0 ? resumeIndex + 1 : 0
        guard packetIndex >= 0, packetIndex <= packetCount else {
            throw ClientError.resumeIndexInvalid("TFT 断点索引非法：\(resumeIndex)/\(packetCount)")
        }
        progress(OTAUpdate(
            stage: "TFT IAP BEGIN 成功；responsePackCount=\(responsePacketCount)，resumeIndex=\(resumeIndex)，共 \(packetCount) 包",
            percent: packetIndex * 100 / max(packetCount, 1),
            packetIndex: packetIndex,
            packetCount: packetCount
        ))

        var retryCount = 0
        var lastPercent = -1
        while packetIndex < packetCount {
            let offset = packetIndex * Self.iapPacketLength
            let length = min(Self.iapPacketLength, firmware.count - offset)
            let chunk = Array(firmware[offset..<(offset + length)])
            let needResponse = !newProtocol
                || responsePacketCount == 0
                || (packetIndex + 1) % responsePacketCount == 0
                || packetIndex == packetCount - 1
            let indexField: UInt8 = !newProtocol
                ? UInt8(packetIndex & 0xFF)
                : (responsePacketCount > 0 ? UInt8(packetIndex % responsePacketCount) : 0)

            var ackStatus: UInt8 = 0
            var acknowledgedIndex = packetIndex
            if needResponse {
                let minimumAckIndex = newProtocol && responsePacketCount > 0
                    ? max(0, packetIndex - responsePacketCount + 1)
                    : packetIndex
                let response = try sendBoardIAPAndWait(
                    boardID: Self.tftBoardID,
                    command: Self.cmdIAPWrite,
                    index: indexField,
                    data: chunk,
                    timeout: Self.tftWriteTimeout,
                    stage: "TFT IAP WRITE \(packetIndex)",
                    minimumAckIndex: minimumAckIndex
                )
                ackStatus = response[6]
                let responseData = Self.iapPayload(response)
                if responseData.count >= 4 {
                    acknowledgedIndex = Int(responseData.uint32LE(at: 0))
                }
            } else {
                try writeEncryptedNoWait(
                    plain: Self.boardPlainFrame(
                        boardID: Self.tftBoardID,
                        command: Self.cmdIAPWrite,
                        index: indexField,
                        data: chunk
                    )
                )
            }

            if ackStatus == 5 && retryCount < 3 {
                retryCount += 1
                packetIndex = (acknowledgedIndex >= 0 && acknowledgedIndex < packetCount)
                    ? acknowledgedIndex + 1
                    : packetIndex + 1
                progress(OTAUpdate(
                    stage: "TFT 请求重传；已重试 \(retryCount)/3，从包 \(packetIndex) 继续",
                    percent: min(99, packetIndex * 100 / packetCount),
                    packetIndex: packetIndex,
                    packetCount: packetCount
                ))
                continue
            }
            guard ackStatus == 0 else {
                throw ClientError.rejected("TFT IAP WRITE（packet \(packetIndex)）", ackStatus)
            }

            retryCount = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            if percent != lastPercent || packetIndex == packetCount {
                progress(OTAUpdate(
                    stage: "TFT 分包中 \(packetIndex)/\(packetCount)",
                    percent: percent,
                    packetIndex: packetIndex,
                    packetCount: packetCount
                ))
                lastPercent = percent
            }
            if packetIndex < packetCount {
                Thread.sleep(forTimeInterval: Self.tftPacketInterval)
            }
        }

        progress(OTAUpdate(
            stage: String(format: "TFT 分包完成，发送 IAP CRC 0x%08X", crc),
            percent: 99,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
        let crcResponse = try sendBoardIAPAndWait(
            boardID: Self.tftBoardID,
            command: Self.cmdIAPCRC,
            index: 0,
            data: [UInt8].uint32LEBytes(crc),
            timeout: Self.tftCRCTimeout,
            stage: "TFT IAP CRC",
            minimumAckIndex: -1
        )
        try Self.requireIAPSuccess(crcResponse, stage: "TFT IAP CRC")

        progress(OTAUpdate(
            stage: "TFT IAP CRC 成功，发送 IAP RESET",
            percent: 99,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
        try writeEncryptedNoWait(
            plain: Self.boardPlainFrame(
                boardID: Self.tftBoardID,
                command: Self.cmdIAPReset,
                index: 0,
                data: []
            )
        )
        Thread.sleep(forTimeInterval: Self.resetSettle)
        progress(OTAUpdate(
            stage: "TFT OTA 完成；若蓝牙断开，等待仪表重启",
            percent: 100,
            packetIndex: packetCount,
            packetCount: packetCount
        ))
    }

    // MARK: - IAP 收发

    private func sendBoardIAPAndWait(
        boardID: UInt8,
        command: UInt8,
        index: UInt8,
        data: [UInt8],
        timeout: TimeInterval,
        stage: String,
        minimumAckIndex: Int
    ) throws -> [UInt8] {
        do {
            return try sendAndWait(
                plain: Self.boardPlainFrame(boardID: boardID, command: command, index: index, data: data),
                isInitial: false,
                timeout: timeout,
                stage: stage
            ) { frame in
                frame.count >= 7
                    && frame[3] == boardID
                    && frame[4] == Self.protocol2BTID
                    && frame[5] >= Self.cmdIAPBegin
                    && frame[5] <= 11
                    && Self.isMatchingAck(frame, minimumAckIndex: minimumAckIndex)
            }
        } catch {
            throw ClientError.writeFailed("\(stage) 失败：\(error.localizedDescription)")
        }
    }

    private static func boardPlainFrame(
        boardID: UInt8,
        command: UInt8,
        index: UInt8,
        data: [UInt8]
    ) -> [UInt8] {
        return [
            0x5A, 0xA5, UInt8(data.count & 0xFF),
            protocol2BTID, boardID, command, index
        ] + data
    }

    private static func isMatchingAck(_ frame: [UInt8], minimumAckIndex: Int) -> Bool {
        if minimumAckIndex < 0 || frame[6] != 0 { return true }
        if frame.count < 11 { return true }
        return Int(Int32(bitPattern: frame.uint32LE(at: 7))) >= minimumAckIndex
    }

    private static func requireIAPSuccess(_ response: [UInt8], stage: String) throws {
        guard response.count >= 7 else {
            throw ClientError.writeFailed("\(stage) 应答过短")
        }
        let status = response[6]
        guard status == 0 else {
            throw ClientError.rejected(stage, status)
        }
    }

    private static func iapPayload(_ response: [UInt8]) -> [UInt8] {
        guard response.count > 7 else { return [] }
        return Array(response[7...])
    }

    // MARK: - 收发核心

    private func sendAndWait(
        plain: [UInt8],
        isInitial: Bool,
        timeout: TimeInterval,
        stage: String,
        predicate: @escaping ([UInt8]) -> Bool,
        interim: (([UInt8]) -> Void)? = nil
    ) throws -> [UInt8] {
        let request = PendingRequest(predicate: predicate, isInitial: isInitial, interim: interim)

        stateLock.lock()
        guard pendingRequest == nil else {
            stateLock.unlock()
            throw ClientError.busy
        }
        guard let encryption else {
            stateLock.unlock()
            throw ClientError.notConnected
        }
        pendingRequest = request
        let requestCounter: Int
        if isInitial {
            requestCounter = 0
        } else {
            requestCounter = counter
            counter += 1
        }
        stateLock.unlock()

        scheduleTimeout(request, after: timeout, stage: stage)

        let wire: [UInt8]
        do {
            wire = isInitial
                ? try encryption.encryptInitial(plain)
                : try encryption.encryptFrame(counter: requestCounter, plainFrame: plain)
        } catch {
            clearPending(request)
            throw error
        }

        do {
            try writeWire(wire, callbackWait: 1.5)
        } catch {
            clearPending(request)
            throw error
        }

        request.semaphore.wait()
        if let result = request.result {
            return result
        }
        throw request.error ?? ClientError.timeout(stage)
    }

    private func writeEncryptedNoWait(plain: [UInt8]) throws {
        stateLock.lock()
        guard let encryption, peripheral != nil, txCharacteristic != nil else {
            stateLock.unlock()
            throw ClientError.notConnected
        }
        let requestCounter = counter
        counter += 1
        stateLock.unlock()

        let wire = try encryption.encryptFrame(counter: requestCounter, plainFrame: plain)
        try writeWire(wire, callbackWait: 1.5)
    }

    private func writeWire(_ wire: [UInt8], callbackWait: TimeInterval) throws {
        stateLock.lock()
        let target = peripheral
        let characteristic = txCharacteristic
        stateLock.unlock()

        guard let target, let characteristic else {
            throw ClientError.notConnected
        }

        let type: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
        let maximum = target.maximumWriteValueLength(for: type)
        guard wire.count <= maximum else {
            throw ClientError.mtuTooSmall(wire.count, maximum)
        }

        // 等待上一条写入释放通道
        let deadline = Date().addingTimeInterval(callbackWait)
        while true {
            stateLock.lock()
            let busy = writeInFlight
            stateLock.unlock()
            if !busy { break }
            if Date() > deadline {
                stateLock.lock()
                writeInFlight = false
                stateLock.unlock()
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        stateLock.lock()
        writeInFlight = true
        lastWriteError = nil
        stateLock.unlock()

        let waiter = DispatchSemaphore(value: 0)
        writeSemaphoreGuard.lock()
        currentWriteWaiter = waiter
        writeSemaphoreGuard.unlock()

        target.writeValue(Data(wire), for: characteristic, type: type)

        if type == .withResponse {
            let outcome = waiter.wait(timeout: .now() + callbackWait)
            writeSemaphoreGuard.lock()
            currentWriteWaiter = nil
            writeSemaphoreGuard.unlock()
            stateLock.lock()
            let error = lastWriteError
            writeInFlight = false
            stateLock.unlock()
            if outcome == .timedOut {
                throw ClientError.writeFailed("等待 GATT 写入回调超时")
            }
            if let error {
                throw ClientError.writeFailed(error.localizedDescription)
            }
        } else {
            Thread.sleep(forTimeInterval: 0.005)
            writeSemaphoreGuard.lock()
            currentWriteWaiter = nil
            writeSemaphoreGuard.unlock()
            stateLock.lock()
            writeInFlight = false
            stateLock.unlock()
        }
    }

    private func scheduleTimeout(_ request: PendingRequest, after seconds: TimeInterval, stage: String) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            if self.pendingRequest === request {
                self.pendingRequest = nil
                request.error = ClientError.timeout(stage)
                self.stateLock.unlock()
                request.semaphore.signal()
                DispatchQueue.main.async {
                    self.delegate?.client(self, didUpdateStatus: "车辆响应超时，已断开连接")
                }
                self.disconnect(reason: "车辆响应超时，已断开连接")
            } else {
                self.stateLock.unlock()
            }
        }
    }

    private func clearPending(_ request: PendingRequest) {
        stateLock.lock()
        if pendingRequest === request {
            pendingRequest = nil
        }
        stateLock.unlock()
    }

    // MARK: - 通知解析

    private func handleNotification(_ data: [UInt8]) {
        var frames: [[UInt8]] = []
        var failure: Error?

        stateLock.lock()
        receiveBuffer.append(contentsOf: data)
        var offset = 0
        while receiveBuffer.count - offset >= 3 {
            if receiveBuffer[offset] != 0x5A || receiveBuffer[offset + 1] != 0xA5 {
                offset += 1
                continue
            }
            let payloadLength = Int(receiveBuffer[offset + 2])
            let wireLength = payloadLength + 13
            if receiveBuffer.count - offset < wireLength { break }
            frames.append(Array(receiveBuffer[offset..<(offset + wireLength)]))
            offset += wireLength
        }
        if offset > 0 {
            receiveBuffer.removeFirst(offset)
        }
        stateLock.unlock()

        for frame in frames {
            do {
                try dispatchFrame(frame)
            } catch {
                failure = error
                break
            }
        }

        if let failure {
            reportLog("接收处理失败：\(failure.localizedDescription)")
            disconnect(reason: failure.localizedDescription)
        }
    }

    private func dispatchFrame(_ frame: [UInt8]) throws {
        var completion: (() -> Void)?
        var failure: Error?

        stateLock.lock()
        if let request = pendingRequest, let encryption {
            do {
                let plain: [UInt8]
                if request.isInitial {
                    plain = try encryption.decryptInitial(frame)
                } else {
                    let decoded = try encryption.decryptFrame(frame)
                    guard decoded.valid else { throw ClientError.macMismatch }
                    if decoded.counter <= highestReceived {
                        stateLock.unlock()
                        return
                    }
                    highestReceived = decoded.counter
                    counter = max(counter, decoded.counter + 1)
                    plain = decoded.plain
                }

                guard plain.count >= 7, plain.count == Int(plain[2]) + 7 else {
                    throw ClientError.lengthMismatch
                }

                if request.predicate(plain) {
                    pendingRequest = nil
                    request.result = plain
                    completion = { request.semaphore.signal() }
                } else if let interim = request.interim {
                    let handler = interim
                    completion = { handler(plain) }
                }
            } catch {
                failure = error
            }
        }
        stateLock.unlock()

        if let failure { throw failure }
        completion?()
    }

    // MARK: - 连接状态

    func disconnect(reason: String) {
        stateLock.lock()
        authenticated = false
        let target = peripheral
        peripheral = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        receiveBuffer.removeAll()
        let request = pendingRequest
        pendingRequest = nil
        stateLock.unlock()

        if let request {
            request.error = ClientError.notConnected
            request.semaphore.signal()
        }
        if let target {
            central.cancelPeripheralConnection(target)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didDisconnect: reason)
        }
    }

    private func resetState() {
        stateLock.lock()
        authenticated = false
        pendingRequest = nil
        receiveBuffer.removeAll()
        counter = 2
        highestReceived = -1
        savedKeyFlag = false
        authParameterBytes = nil
        serial = ""
        encryption = nil
        stateLock.unlock()
    }

    // MARK: - 工具

    private func reportStatus(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didUpdateStatus: message)
        }
    }

    private func reportLog(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didLog: message)
        }
    }

    private func reportIdentity(_ identity: Identity) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didIdentify: identity)
        }
    }

    static func hexBytes(_ value: String) throws -> [UInt8] {
        guard let bytes = [UInt8](hex: value) else {
            throw ClientError.invalidFrame
        }
        return bytes
    }

    private static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "已开启"
        case .poweredOff: return "未开启"
        case .unauthorized: return "未授权"
        case .unsupported: return "设备不支持"
        case .resetting: return "正在重置"
        case .unknown: return "状态未知"
        @unknown default: return "未知"
        }
    }

    private final class PendingRequest {
        let predicate: ([UInt8]) -> Bool
        let isInitial: Bool
        var interim: (([UInt8]) -> Void)?
        let semaphore = DispatchSemaphore(value: 0)
        var result: [UInt8]?
        var error: Error?

        init(
            predicate: @escaping ([UInt8]) -> Bool,
            isInitial: Bool,
            interim: (([UInt8]) -> Void)?
        ) {
            self.predicate = predicate
            self.isInitial = isInitial
            self.interim = interim
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension VehicleBLEClient: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        reportLog("central_state=\(Self.describe(central.state))")
        if central.state != .poweredOn {
            reportStatus("蓝牙不可用：\(Self.describe(central.state))")
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertisedName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? ""
        stateLock.lock()
        if scanning {
            peripheralCache[peripheral.identifier] = peripheral
        }
        stateLock.unlock()
        guard !advertisedName.isEmpty else { return }
        let rssi = RSSI.intValue
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didDiscover: peripheral.identifier, name: advertisedName, rssi: rssi)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        reportStatus("GATT 已连接，正在发现 Ninebot 服务…")
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceNordic, Self.serviceNinebot])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        disconnect(reason: "GATT 连接失败：\(error?.localizedDescription ?? "未知错误")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        stateLock.lock()
        authenticated = false
        self.peripheral = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        receiveBuffer.removeAll()
        let request = pendingRequest
        pendingRequest = nil
        stateLock.unlock()
        if let request {
            request.error = ClientError.notConnected
            request.semaphore.signal()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.client(self, didDisconnect: "车辆蓝牙已断开")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension VehicleBLEClient: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            disconnect(reason: "服务发现失败：\(error.localizedDescription)")
            return
        }
        let services = peripheral.services ?? []
        var matched = services.first { $0.uuid == Self.serviceNordic }
        var txUUID = Self.txNordic
        var rxUUID = Self.rxNordic
        if matched == nil {
            matched = services.first { $0.uuid == Self.serviceNinebot }
            txUUID = Self.txNinebot
            rxUUID = Self.rxNinebot
        }
        guard let matched else {
            services.forEach { service in
                reportLog("GATT service \(service.uuid.uuidString)")
            }
            disconnect(reason: ClientError.missingService.localizedDescription)
            return
        }
        reportLog("匹配 Ninebot service=\(matched.uuid.uuidString)")
        peripheral.discoverCharacteristics([txUUID, rxUUID], for: matched)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            disconnect(reason: "特征发现失败：\(error.localizedDescription)")
            return
        }
        var tx: CBCharacteristic?
        var rx: CBCharacteristic?
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == Self.txNordic || characteristic.uuid == Self.txNinebot {
                tx = characteristic
            }
            if characteristic.uuid == Self.rxNordic || characteristic.uuid == Self.rxNinebot {
                rx = characteristic
            }
        }
        guard let tx, let rx else {
            disconnect(reason: ClientError.missingCharacteristic.localizedDescription)
            return
        }
        stateLock.lock()
        txCharacteristic = tx
        rxCharacteristic = rx
        stateLock.unlock()
        reportLog(String(
            format: "tx_properties=0x%02X rx_properties=0x%02X",
            UInt32(tx.properties.rawValue & 0xFFFF),
            UInt32(rx.properties.rawValue & 0xFFFF)
        ))
        peripheral.setNotifyValue(true, for: rx)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            disconnect(reason: "启用车辆通知失败：\(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else {
            disconnect(reason: "车辆通知通道未启用")
            return
        }
        startHandshake()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            reportLog("通知读取失败：\(error.localizedDescription)")
            return
        }
        guard let value = characteristic.value else { return }
        handleNotification([UInt8](value))
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        stateLock.lock()
        writeInFlight = false
        lastWriteError = error
        stateLock.unlock()
        writeSemaphoreGuard.lock()
        let waiter = currentWriteWaiter
        currentWriteWaiter = nil
        writeSemaphoreGuard.unlock()
        waiter?.signal()
    }

    private func startHandshake() {
        let encryptionInstance: NinebotEncryption2
        do {
            encryptionInstance = try NinebotEncryption2(bluetoothName: currentDeviceName)
        } catch {
            disconnect(reason: "Encryption2 初始化失败：\(error.localizedDescription)")
            return
        }
        stateLock.lock()
        encryption = encryptionInstance
        stateLock.unlock()
        reportStatus("蓝牙通道已连接，正在识别车辆…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.precomm()
            } catch {
                self.disconnect(reason: error.localizedDescription)
            }
        }
    }
}
