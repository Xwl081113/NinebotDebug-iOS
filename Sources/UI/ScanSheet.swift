//
//  ScanSheet.swift
//  NinebotDebug
//
//  扫描列表：无服务过滤，按广播名前四位匹配车型；附免责声明提示。
//

import SwiftUI

struct ScanSheet: View {

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if model.scanHits.isEmpty {
                    emptyState
                } else {
                    hitList
                }
                footer
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { model.stopScan() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("扫描车辆")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.primaryText)
                Text(model.isScanning ? "正在扫描 \(model.scanHits.count) 台设备…" : "扫描已停止")
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Button(model.isScanning ? "停止" : "开始") {
                if model.isScanning {
                    model.stopScan()
                } else {
                    model.startScan()
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.accent)

            Button("关闭") { dismiss() }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 34))
                .foregroundStyle(Theme.secondaryText)
            Text("还没有发现广播")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.primaryText)
            Text("请打开车辆电源、靠近仪表，并确认系统蓝牙与权限已开启。")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 40)
            Spacer()
        }
    }

    private var hitList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(model.scanHits.sorted { $0.rssi > $1.rssi }) { hit in
                    Button {
                        model.connect(hit)
                        dismiss()
                    } label: {
                        row(for: hit)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    private func row(for hit: ScanHit) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.name)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                if let label = hit.modelLabel {
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                } else {
                    Text("未收录的代号，可手动选择方案")
                        .font(.caption2)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(hit.rssi) dBm")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(hit.rssi > -70 ? Theme.success : Theme.secondaryText)
                Text(Self.timeFormatter.string(from: hit.lastSeen))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText.opacity(0.7))
            }
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.separator, lineWidth: 1)
                )
        )
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("请确认选中的是你自己的车辆")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.warning)
            Text("广播名通常是车辆 SN 前 15 位。向他人车辆写入固件既可能损坏设备，也可能违反法律。")
                .font(.caption2)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(Theme.surface.opacity(0.9))
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
