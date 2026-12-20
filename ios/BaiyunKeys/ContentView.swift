import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var store = DoorStore.shared
    @StateObject private var unlocker = UnlockController.shared
    @State private var selectedTab = 0
    @State private var alertMessage: String?
    @State private var showAlert = false

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView()
                .tabItem { Label("首页", systemImage: "lock.open.fill") }
                .tag(0)
            ConfigView()
                .tabItem { Label("配置", systemImage: "gearshape.fill") }
                .tag(1)
            HelpView()
                .tabItem { Label("帮助", systemImage: "questionmark.circle.fill") }
                .tag(2)
        }
        .accentColor(.blue)
        .environmentObject(store)
        .environmentObject(unlocker)
        .onOpenURL { url in
            handleURL(url)
        }
        .alert("提示", isPresented: $showAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func presentAlert(_ message: String) {
        alertMessage = message
        showAlert = true
    }

    /// baiyunkeys://unlock 开当前门禁；baiyunkeys://door?sharedDoor=... 导入分享门禁
    private func handleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "baiyunkeys" else { return }
        let host = url.host?.lowercased() ?? ""
        if host == "unlock" {
            selectedTab = 0
            guard let door = store.current else {
                presentAlert("还没有配置门禁，请先在配置页添加。")
                return
            }
            Task {
                _ = try? await unlocker.unlock(door: door)
            }
            return
        }
        if host == "door" {
            switch BackupCodec.parseShareURL(url) {
            case .success(let config):
                let result = store.importDoors([config])
                if result.imported.isEmpty {
                    presentAlert("门禁已存在，已为你选中。")
                    if let existing = store.items.first(where: {
                        $0.mac == config.mac && $0.key == config.key &&
                        $0.bluetoothName == config.bluetoothName
                    }) {
                        store.setActive(id: existing.id)
                    }
                } else {
                    presentAlert("已导入分享门禁：\(config.displayName)")
                }
                selectedTab = 0
            case .expired:
                presentAlert("分享链接已过期，请重新分享。")
            case .invalid:
                presentAlert("分享门禁数据无效。")
            }
        }
    }
}

/// 系统分享面板
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
