import SwiftUI

struct HelpView: View {
    var body: some View {
        NavigationView {
            List {
                Section("使用说明") {
                    helpRow(title: "1. 添加门禁",
                            body: "在「配置」页用手机号+身份证号自动获取，或手动填写门禁名称、MAC、Key、蓝牙名称后保存。支持多套门禁，首页可切换。")
                    helpRow(title: "2. 开锁",
                            body: "靠近门锁，打开蓝牙，在首页点「开锁」。开锁全程离线走蓝牙，不需要网络。")
                    helpRow(title: "3. 备份参数",
                            body: "获取到参数后请立即在「配置」页复制备份并妥善保存。重装 App 后可用「粘贴导入备份」恢复。")
                    helpRow(title: "4. 快速开锁与自动重发",
                            body: "「配置」页可开启快速开锁（打开 App 自动开一次）和自动重发（扫描超时自动重试，次数与超时可调）。")
                }

                Section("快捷指令 / 自动化") {
                    helpRow(title: "添加「开门」快捷指令",
                            body: "打开系统「快捷指令」App，搜索「包子的key」或「开门」，添加后可选择要打开的门禁（不选则开当前门禁），也可直接对 Siri 说「用包子的key开门」。")
                    helpRow(title: "放到桌面 / 锁屏",
                            body: "在快捷指令里把「开门」添加到主屏幕，或在 iOS 17+ 的锁屏/控制中心控件中绑定该快捷指令，点一下即可开门，无需打开 App。")
                    helpRow(title: "自动化：到家自动开门",
                            body: "快捷指令 → 自动化 → 到达某地点（或连接家里 Wi-Fi）→ 运行「开门」。注意蓝牙距离有限，建议把触发地点设在楼栋门口附近，并保留手动确认以防误开。")
                    helpRow(title: "URL Scheme",
                            body: "baiyunkeys://unlock 可从其他 App/自动化打开并开当前门禁；分享链接 baiyunkeys://door?sharedDoor=… 打开后可导入门禁（24 小时过期）。")
                }

                Section("常见问题") {
                    helpRow(title: "扫描不到门锁",
                            body: "确认已开启蓝牙并授权本 App、尽量靠近门锁、蓝牙名称填写正确。仍不行可开启自动重发，或在配置页打开调试日志查看扫描记录。")
                    helpRow(title: "握手失败 / 密钥不匹配",
                            body: "多为 Key 或 MAC 与门锁不对应，请重新自动获取参数，或核对备份文本后重新导入。")
                    helpRow(title: "自动获取失败",
                            body: "确认身份证号无误、网络正常。短信登录与抓包导入为实验功能，失败时优先用身份证方式。")
                }

                Section("免责声明") {
                    Text("本 App 仅供本人管理自有门禁使用，请勿用于未经授权的门禁。门禁参数（MAC、Key、蓝牙名称）仅保存在本机，分享链接包含完整参数，请勿发给不可信的人。手机号与身份证号仅用于向平安白云接口查询，不会保存在本机。因参数泄露、误操作或不当使用造成的后果由使用者自行承担。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("版本 2.5.7")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("帮助")
        }
        .navigationViewStyle(.stack)
    }

    private func helpRow(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.bold())
            Text(body)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}
