import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var store: DoorStore
    @EnvironmentObject private var unlocker: UnlockController
    @AppStorage("indexParamsHidden") private var paramsHidden = false
    @AppStorage("doorLogEnabled") private var logEnabled = false
    @AppStorage("disclaimerAccepted") private var disclaimerAccepted = false
    @State private var quickUnlockAttempted = false
    @State private var showDisclaimer = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 20) {
                    doorCard
                    unlockButton
                    if !unlocker.statusMessage.isEmpty {
                        Text(unlocker.statusMessage)
                            .font(.subheadline)
                            .foregroundColor(unlocker.statusIsError ? .red : .secondary)
                            .multilineTextAlignment(.center)
                    }
                    if logEnabled {
                        logSection
                    }
                }
                .padding()
            }
            .navigationTitle("包子的key")
            .onAppear {
                if !disclaimerAccepted {
                    showDisclaimer = true
                }
                scheduleQuickUnlock()
            }
            .alert("免责声明", isPresented: $showDisclaimer) {
                Button("我已阅读并同意") {
                    disclaimerAccepted = true
                }
            } message: {
                Text("本 App 仅供本人管理自有门禁使用。门禁参数仅保存在本机，请勿分享给他人；因参数泄露或不当使用造成的后果由使用者自行承担。")
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 当前门禁卡片

    @ViewBuilder
    private var doorCard: some View {
        if let door = store.current {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "house.fill")
                        .foregroundColor(.blue)
                    Text(paramsHidden ? Masking.maskName(door.doorName) : door.displayName)
                        .font(.headline)
                    Spacer()
                    Button {
                        paramsHidden.toggle()
                    } label: {
                        Image(systemName: paramsHidden ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(paramsHidden ? "显示参数" : "隐藏参数")
                }

                if store.items.count > 1 {
                    Menu {
                        ForEach(store.items) { item in
                            Button {
                                store.setActive(id: item.id)
                            } label: {
                                if item.id == door.id {
                                    Label(item.displayName, systemImage: "checkmark")
                                } else {
                                    Text(item.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text("切换门禁")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .font(.subheadline)
                    }
                }

                paramRow(label: "MAC",
                         value: paramsHidden ? Masking.maskMac(door.mac) : door.mac,
                         copyValue: door.mac)
                paramRow(label: "Key",
                         value: paramsHidden ? Masking.maskMiddle(door.key, prefix: 4, suffix: 4) : door.key,
                         copyValue: door.key)
                paramRow(label: "蓝牙名称",
                         value: paramsHidden ? Masking.maskMiddle(door.bluetoothName, prefix: 1, suffix: 1)
                                             : door.bluetoothName,
                         copyValue: door.bluetoothName)
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .cornerRadius(16)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "lock.slash")
                    .font(.largeTitle)
                    .foregroundColor(.secondary)
                Text("还没有配置门禁")
                    .font(.headline)
                Text("请到「配置」页自动获取或手动添加门禁参数。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(16)
        }
    }

    private func paramRow(label: String, value: String, copyValue: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value.isEmpty ? "未填写" : value)
                .font(.system(.subheadline, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                UIPasteboard.general.string = copyValue
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
            }
            .accessibilityLabel("复制\(label)")
        }
    }

    // MARK: 开锁按钮

    @ViewBuilder
    private var unlockButton: some View {
        if unlocker.isUnlocking {
            VStack(spacing: 12) {
                ProgressView()
                Button(role: .destructive) {
                    unlocker.cancel()
                } label: {
                    Text("中断开锁")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        } else {
            Button {
                guard let door = store.current else { return }
                Task { _ = try? await unlocker.unlock(door: door) }
            } label: {
                Label("开锁", systemImage: "lock.open.fill")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.current?.isValid != true)
        }
    }

    // MARK: 日志

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("调试日志")
                    .font(.headline)
                Spacer()
                Button("复制") {
                    UIPasteboard.general.string = unlocker.logsText
                }
                .font(.subheadline)
                Button("清空") {
                    unlocker.clearLogs()
                }
                .font(.subheadline)
            }
            ScrollView {
                Text(unlocker.logs.isEmpty ? "暂无日志" : unlocker.logsText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 240)
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        }
    }

    // MARK: 快速开锁（打开 App 自动开一次）

    private func scheduleQuickUnlock() {
        guard Settings.quickUnlockEnabled, !quickUnlockAttempted,
              let door = store.current, door.isValid, !unlocker.isUnlocking else {
            return
        }
        quickUnlockAttempted = true
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            _ = try? await unlocker.unlock(door: door)
        }
    }
}
