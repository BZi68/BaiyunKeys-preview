# BaiyunKeys iOS（包子的key）

广州市白云区蓝牙门禁的 iOS 原生 App，SwiftUI + CoreBluetooth，无第三方依赖，iOS 16+。
显示名「包子的key」，bundle id `com.baiyunkeys.app`，版本 2.5.7。

## 功能

- 多套门禁管理：名称 / MAC / Key / 蓝牙名称，增删改、切换当前、参数打码
- 蓝牙离线开锁：扫描匹配（蓝牙名称 / 广播 MAC）、DES 握手协议、回执解析、取消中断
- 快速开锁（打开 App 自动开一次）、自动重发（扫描超时重试，次数/超时可调）、开锁成功通知
- 自动获取门禁：手机号 + 身份证号调用平安白云接口导入（身份证/手机号不保存）
- 短信验证码登录（实验，接口字段未经证实）、抓包凭据导入（实验，HAR/文本提取 openId 与加密串）
- 会话与抓包凭据存 Keychain，可一键重新获取 / 退出清除
- 备份导出/导入（文本格式与微信小程序一致）、分享链接 `baiyunkeys://door?sharedDoor=…`（24 小时过期）
- 快捷指令：AppIntents「开门」（可选门禁、Siri 短语、后台开锁），URL Scheme `baiyunkeys://unlock`
- 调试日志（开关、复制、清空）

## 与旧版数据兼容

- 门禁配置存 UserDefaults key `doorConfig`，JSON 结构 `{version:2, currentId, items:[{id,doorName,mac,key,bluetoothName,logEnabled}]}`，与旧版/小程序一致；同 bundle id 覆盖安装可保留已有门禁。
- 设置 keys 沿用旧版：`quickUnlockEnabled`、`autoRetryUnlockEnabled`、`autoRetryUnlockCount`、`autoRetryUnlockTimeout`、`unlockNotifyEnabled`、`doorLogEnabled`、`indexParamsHidden`、`lastDoorDeviceMap`。

## 构建（GitHub Actions，未签名 IPA）

仓库结构约定：本目录内容放在仓库 `ios/` 下，workflow 放在仓库根 `.github/workflows/build-ipa.yml`。

推送到 `master` 且改动 `ios/**`（或手动 workflow_dispatch）后，macOS runner 会：

1. 安装 XcodeGen，从 `ios/icon.b64` 解码生成 App 图标 PNG
2. `xcodegen generate` 按 `ios/project.yml` 生成工程（Info.plist 由 XcodeGen 注入：蓝牙权限文案、URL scheme、后台蓝牙模式、显示名、版本）
3. `xcodebuild` 以 `CODE_SIGNING_ALLOWED=NO` 编译 Release
4. 打包 `BaiyunKeys-unsigned.ipa`，上传 artifact，并发布到 Release tag `ipa-latest`（覆盖同名文件）

本地有 Mac 时也可手动构建：

```bash
cd ios
base64 -d icon.b64 > BaiyunKeys/Assets.xcassets/AppIcon.appiconset/icon-1024.png
xcodegen generate
open BaiyunKeys.xcodeproj
```

## 侧载安装

产物是未签名 IPA，需用 TrollStore / AltStore / SideStore 等工具重签名后安装。
覆盖安装旧版（同 bundle id）可保留门禁配置；若侧载工具改了 bundle id，则需用备份文本重新导入。

CI: push to master builds unsigned IPA via ios/ci/build.sh
