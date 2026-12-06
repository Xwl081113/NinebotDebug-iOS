//
//  RootView.swift
//  NinebotDebug
//
//  主界面：连接与认证、固件方案、写入、进度与日志。
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {

    @StateObject private var model = AppModel()
    @State private var showScanSheet = false
    @State private var showDisclaimer = true
    @State private var showDisImporter = false
    @State private var showTftImporter = false
    @State private var expandedLogs = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    header
                    connectionCard
                    firmwareCard
                    progressCard
                    logCard
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 20)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showScanSheet) {
            ScanSheet(model: model)
        }
        .sheet(isPresented: $showDisclaimer) {
            DisclaimerSheet(onAccept: { showDisclaimer = false })
        }
        .fileImporter(
            isPresented: $showDisImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result, kind: .dis)
        }
        .fileImporter(
            isPresented: $showTftImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result, kind: .tft)
        }
        .alert(item: $model.dialog) { dialog in
            alert(for: dialog)
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("九号调试")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                StatusPill(text: model.connectionState.label, color: model.connectionState.color)
            }
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 连接卡片

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "连接与认证",
                subtitle: "扫描 Ninebot BLE 广播，Encryption2 认证后才可写入"
            )

            FieldRow(label: "蓝牙设备", value: model.identity == nil ? "—" : model.client.currentDeviceName, mono: true)
            FieldRow(label: "序列号", value: model.maskedSerial, mono: true)
            FieldRow(label: "车型", value: model.vehicleModelLabel)
            FieldRow(label: "认证", value: model.isAuthenticated ? "Encryption2 已认证" : "未认证")
            FieldRow(label: "本地密钥", value: model.hasKeyInStore ? "Keychain 已保存" : "无（需临时配对）")

            HStack(spacing: 10) {
                Button(model.isScanning ? "停止扫描" : "扫描车辆") {
                    if model.isScanning {
                        model.stopScan()
                    } else {
                        showScanSheet = true
                        model.startScan()
                    }
                }
                .buttonStyle(SecondaryButtonStyle())

                Button(model.hasKeyInStore || model.hasSavedKey ? "认证" : "临时配对") {
                    model.pairOrLogin()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isBusy || model.isWriting)
            }

            if model.connectionState != .idle {
                Button("断开连接") { model.disconnect() }
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .card()
    }

    // MARK: - 固件卡片

    private var firmwareCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(
                title: "固件写入",
                subtitle: "所有写入都需要两次独立确认；\(model.voltageSourceNote)"
            )

            Menu {
                ForEach(model.profileOptions) { profile in
                    Button(profile.displayName) {
                        model.selectProfile(profile.id)
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("固件方案")
                            .font(.caption2)
                            .foregroundStyle(Theme.secondaryText)
                        Text(model.currentProfile.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .foregroundStyle(Theme.secondaryText)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.surfaceElevated)
                )
            }

            firmwareGroup(kind: .dis)
            Divider().overlay(Theme.separator)
            firmwareGroup(kind: .tft)
        }
        .card()
    }

    private func firmwareGroup(kind: FirmwareItem.Kind) -> some View {
        let custom = kind == .dis ? model.customDIS : model.customTFT
        let items = kind == .dis ? model.currentProfile.disItems : model.currentProfile.tftItems
        let selected = kind == .dis ? model.selectedDISItem : model.selectedTFTItem

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(kind.rawValue) 固件")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Text("\(items.count) 个内置 / 自定义 \(custom == nil ? "未载入" : "已载入")")
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
            }

            if items.isEmpty {
                Text(kind == .tft ? "当前方案没有内置 TFT 固件，可载入自定义文件。" : "当前方案没有内置固件。")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }

            ForEach(items) { item in
                Button {
                    if kind == .dis { model.selectDIS(item) } else { model.selectTFT(item) }
                } label: {
                    firmwareRow(item: item, isSelected: selected?.id == item.id)
                }
                .buttonStyle(.plain)
            }

            if let custom {
                Button {
                    if kind == .dis {
                        model.selectedDISItem = nil
                    } else {
                        model.selectedTFTItem = nil
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(custom.fileName)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(1)
                            Text("自定义")
                                .font(.caption2)
                                .foregroundStyle(Theme.warning)
                        }
                        Text("\(custom.byteCount) 字节 · SHA-256 \(custom.sha256.prefix(16))…")
                            .font(.caption2)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected == nil ? Theme.accentSoft : Theme.surfaceElevated)
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button("选择自定义文件") {
                    if kind == .dis { showDisImporter = true } else { showTftImporter = true }
                }
                .buttonStyle(SecondaryButtonStyle())

                Button("写入 \(kind.rawValue)") {
                    if custom != nil, selected == nil {
                        model.requestWriteCustom(kind: kind)
                    } else if let selected {
                        model.requestWrite(item: selected)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isWriting || !model.isAuthenticated || (selected == nil && custom == nil))
            }
        }
    }

    private func firmwareRow(item: FirmwareItem, isSelected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .font(.footnote)
                .foregroundStyle(isSelected ? Theme.accent : Theme.secondaryText)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.primaryText)
                    if item.isSpeedVariant {
                        badge("解速", color: Theme.warning)
                    }
                    if item.isRescue {
                        badge("救援", color: Theme.success)
                    }
                    if item.isVoltageVariant {
                        badge("电压", color: Theme.accent)
                    }
                }
                Text(item.note)
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
                Text("\(item.expectedSize) 字节 · \(item.sha256.prefix(12))…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Theme.accentSoft : Theme.surfaceElevated)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    // MARK: - 进度卡片

    private var progressCard: some View {
        Group {
            if let ota = model.ota {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "\(ota.kind.rawValue) 写入进度", subtitle: ota.fileName)
                    ProgressView(value: Double(ota.percent), total: 100)
                        .tint(ota.failure == nil ? Theme.accent : Theme.warning)
                    HStack {
                        Text("\(ota.percent)%")
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        Spacer()
                        Text("\(ota.packetIndex)/\(ota.packetCount) 包")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    if let remaining = ota.estimatedRemaining, !ota.isFinished {
                        Text("预计剩余 \(formatDuration(remaining))")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Text(ota.stage)
                        .font(.caption)
                        .foregroundStyle(ota.failure == nil ? Theme.secondaryText : Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .card()
            }
        }
    }

    // MARK: - 日志卡片

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "运行日志", subtitle: "\(model.logs.count) 行")
                Spacer()
                Button(expandedLogs ? "收起" : "展开") {
                    expandedLogs.toggle()
                }
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                Button("复制") {
                    UIPasteboard.general.string = model.copyLogs()
                }
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.logs.suffix(expandedLogs ? 400 : 40)) { line in
                        Text("[\(Self.timeFormatter.string(from: line.timestamp))] \(line.text)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: expandedLogs ? 320 : 140)
            .textSelection(.enabled)
        }
        .card()
    }

    // MARK: - 工具

    private func alert(for dialog: Dialog) -> Alert {
        if let confirmTitle = dialog.confirmTitle {
            let primary: Alert.Button = dialog.isDestructive
                ? .destructive(Text(confirmTitle)) { dialog.onConfirm?() }
                : .default(Text(confirmTitle)) { dialog.onConfirm?() }
            return Alert(
                title: Text(dialog.title),
                message: Text(dialog.message),
                primaryButton: primary,
                secondaryButton: .cancel(Text("取消")) { model.dismissDialog() }
            )
        }
        return Alert(
            title: Text(dialog.title),
            message: Text(dialog.message),
            dismissButton: .default(Text("知道了")) { model.dismissDialog() }
        )
    }

    private func handleImport(_ result: Result<[URL], Error>, kind: FirmwareItem.Kind) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            model.importFirmware(url: url, kind: kind)
        case .failure(let error):
            model.presentError("选择文件失败", error.localizedDescription)
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

// MARK: - 免责声明

struct DisclaimerSheet: View {
    let onAccept: () -> Void

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text("固件写入免责声明")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.primaryText)

                ScrollView {
                    Text(Self.text)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .lineSpacing(4)
                }
                .frame(maxHeight: 420)

                Button("我已阅读并了解风险", action: onAccept)
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding(22)
        }
    }

    private static let text = """
    本工具通过 BLE 向 Ninebot 仪表控制器写入固件，属于高风险操作，仅限自有车辆与自担风险的调试场景。

    1. 刷写可能导致仪表变砖、车辆无法启动或功能异常，请提前确认电池电量充足，并备份原厂固件。
    2. 写入过程中请保持手机与车辆贴近，不要锁屏、切换 App 或离开蓝牙范围。
    3. 部分固件会修改显示速度或限速逻辑。在中国大陆，改装电动自行车限速装置违反强制性国家标准，上路行驶可能被处罚，并显著提高事故风险；请仅在封闭场地调试，不要用于公共道路。
    4. 固件来自第三方上传或上游开源仓库，作者不对固件内容、合法性、适配性做任何担保。
    5. 车辆在保修期内刷写第三方固件可能导致保修失效。

    继续使用即表示你已理解并接受上述风险。
    """
}
