import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ConfigView: View {
@EnvironmentObject private var store: DoorStore

// 编辑表单
@State private var editingId: String?
@State private var doorName = ""
@State private var mac = ""
@State private var key = ""
@State private var bluetoothName = ""

// 自动获取 / 短信
@State private var phone = ""
@State private var idcardNo = ""
@State private var smsCode = ""
@State private var fetching = false
@State private var sendingCode = false
@State private var hasSession = Keychain.readSession() != nil

// 抓包导入
@State private var captureText = ""
@State private var showFileImporter = false
@State private var hasCaptureCredentials = Keychain.readCaptureCredentials() != nil

// 备份 / 分享
@State private var showImportSheet = false
@State private var importText = ""
@State private var showExportSheet = false
@State private var exportSelection: Set<String> = []
@State private var shareItems: [Any]?
@State private var showShareSheet = false
@State private var showShareRiskAlert = false
@State private var pendingBackupText: String?

// 提示
@State private var alertMessage: String?
@State private var showAlert = false
@State private var showBackupReminder = false

// 设置（keys 沿用旧版）
@AppStorage("doorLogEnabled") private var logEnabled = false
@AppStorage("quickUnlockEnabled") private var quickUnlockEnabled = false
@AppStorage("autoRetryUnlockEnabled") private var autoRetryEnabled = false
@AppStorage("autoRetryUnlockCount") private var autoRetryCount = 8
@AppStorage("autoRetryUnlockTimeout") private var autoRetryTimeout = 10
@AppStorage("unlockNotifyEnabled") private var notifyEnabled = false

var body: some View {
NavigationView {
Form {
doorListSection
editSection
autoFetchSection
smsSection
sessionSection
captureSection
backupSection
settingsSection
}
.navigationTitle("配置")
.onAppear {
loadCurrentIntoForm()
hasSession = Keychain.readSession() != nil
hasCaptureCredentials = Keychain.readCaptureCredentials() != nil
if autoRetryCount == 0 { autoRetryCount = 8}
if autoRetryTimeout == 0 { autoRetryTimeout = 10}
}
.alert("提示", isPresented: $showAlert) {
Button("知道了", role:.cancel) {}
} message: {
Text(alertMessage ?? "")
}
.alert("请立即备份", isPresented: $showBackupReminder) {
Button("复制备份") {
if let pendingBackupText {
UIPasteboard.general.string = pendingBackupText
}
}
Button("稍后再说", role:.cancel) {}
} message: {
Text("已获取门禁参数，请立即复制备份并妥善保存，以便随时恢复使用。iOS 需保留蓝牙名称。")
}
.alert("分享风险提醒", isPresented: $showShareRiskAlert) {
Button("继续分享", role:.destructive) { shareCurrentDoor()}
Button("取消", role:.cancel) {}
} message: {
Text("分享链接包含完整门禁参数（MAC、Key、蓝牙名称），拿到链接的人即可开门。链接 24 小时后过期，请只发给可信的人。")
}
.sheet(isPresented: $showShareSheet) {
if let shareItems {
ShareSheet(items: shareItems)
}
}
.sheet(isPresented: $showImportSheet) { importSheet}
.sheet(isPresented: $showExportSheet) { exportSheet}
.fileImporter(isPresented: $showFileImporter,
allowedContentTypes: [.json,.text,.data]) { result in
handleCaptureFile(result)
}
}
.navigationViewStyle(.stack)
}

// MARK: - 门禁列表

private var doorListSection: some View {
Section("我的门禁") {
if store.items.isEmpty {
Text("暂无门禁，请在下方自动获取或手动添加。")
.foregroundColor(.secondary)
}
ForEach(store.items) { item in
Button {
store.setActive(id: item.id)
loadIntoForm(item)
} label: {
HStack {
VStack(alignment:.leading) {
Text(item.displayName)
.foregroundColor(.primary)
Text(item.mac)
.font(.caption)
.foregroundColor(.secondary)
}
Spacer()
if item.id == store.current?.id {
Image(systemName: "checkmark.circle.fill")
.foregroundColor(.blue)
}
}
}
}
.onDelete { offsets in
for index in offsets {
store.delete(id: store.items[index].id)
}
loadCurrentIntoForm()
}
Button {
editingId = nil
doorName = ""
mac = ""
key = ""
bluetoothName = ""
} label: {
Label("新增门禁", systemImage: "plus.circle")
}
}
}

// MARK: - 手动编辑

private var editSection: some View {
Section(editingId == nil ? "手动添加" : "编辑门禁") {
TextField("门禁名称", text: $doorName)
TextField("MAC（如 AA:BB:CC:DD:EE:FF）", text: $mac)
.autocapitalization(.allCharacters)
.disableAutocorrection(true)
TextField("Key（16-32 位十六进制）", text: $key)
.autocapitalization(.allCharacters)
.disableAutocorrection(true)
TextField("蓝牙名称（必填）", text: $bluetoothName)
.autocapitalization(.allCharacters)
.disableAutocorrection(true)
Button("保存") { saveForm()}
.disabled(!canSave)
if editingId != nil {
Button("删除此门禁", role:.destructive) {
if let editingId { store.delete(id: editingId)}
loadCurrentIntoForm()
}
}
}
}

private var canSave: Bool {
!doorName.trimmingCharacters(in:.whitespaces).isEmpty &&
DoorValidator.isValidMac(DoorValidator.sanitizeMac(mac)) &&
DoorValidator.isValidKey(key) &&
!DoorValidator.sanitizeBluetoothName(bluetoothName).isEmpty
}

private func saveForm() {
let name = doorName.trimmingCharacters(in:.whitespaces)
if store.existsSameName(name, excludingId: editingId) {
presentAlert("门禁名称重复，请重新命名后再保存。")
return
}
let config = DoorConfig(id: editingId ?? DoorConfig.generateId(),
doorName: name, mac: mac, key: key,
bluetoothName: bluetoothName,
logEnabled: logEnabled)
let saved = store.save(config)
loadIntoForm(saved)
presentAlert("保存成功。")
}

private func loadCurrentIntoForm() {
if let current = store.current {
loadIntoForm(current)
} else {
editingId = nil
doorName = ""
mac = ""
key = ""
bluetoothName = ""
}
}

private func loadIntoForm(_ config: DoorConfig) {
editingId = config.id
doorName = config.doorName
mac = config.mac
key = config.key
bluetoothName = config.bluetoothName
}

// MARK: - 身份证自动获取

private var autoFetchSection: some View {
Section {
TextField("手机号（可不填）", text: $phone)
.keyboardType(.phonePad)
TextField("身份证号", text: $idcardNo)
.autocapitalization(.allCharacters)
.disableAutocorrection(true)
Button {
fetchByIdCard()
} label: {
HStack {
Text("自动获取门禁")
if fetching { Spacer(); ProgressView()}
}
}
.disabled(fetching || idcardNo.trimmingCharacters(in:.whitespaces).isEmpty)
} header: {
Text("自动获取")
} footer: {
Text("手机号与身份证号仅用于本次向平安白云接口查询，不会保存在本机。")
}
}

private func fetchByIdCard() {
fetching = true
let phoneValue = phone
let idValue = idcardNo.trimmingCharacters(in:.whitespaces).uppercased()
Task {
defer { fetching = false}
do {
let doors = try await APIService.fetchDoorsByIdCard(
phone: phoneValue, idcardNo: idValue)
phone = ""
idcardNo = ""
hasSession = true
handleImported(doors)
} catch {
presentAlert("获取配置失败：\(error.localizedDescription)")
}
}
}

// MARK: - 短信验证码登录

private var smsSection: some View {
Section {
TextField("手机号", text: $phone)
.keyboardType(.phonePad)
HStack {
TextField("短信验证码", text: $smsCode)
.keyboardType(.numberPad)
Button(sendingCode ? "发送中…" : "发送验证码") {
sendCode()
}
.disabled(sendingCode || phone.count < 11)
}
Button("短信登录并获取门禁") { fetchBySMS()}
.disabled(fetching || phone.count < 11 || smsCode.isEmpty)
} header: {
Text("短信验证码登录")
} footer: {
Text("短信接口字段未经证实，如失败请改用上方身份证方式。")
}
}

private func sendCode() {
sendingCode = true
let phoneValue = phone
Task {
defer { sendingCode = false}
do {
try await APIService.sendVerifyCode(phone: phoneValue)
presentAlert("验证码已发送，请查收短信。")
} catch {
presentAlert(error.localizedDescription)
}
}
}

private func fetchBySMS() {
fetching = true
let phoneValue = phone
let codeValue = smsCode
Task {
defer { fetching = false}
do {
let doors = try await APIService.fetchDoorsBySMS(
phone: phoneValue, verifyCode: codeValue)
smsCode = ""
hasSession = true
handleImported(doors)
} catch {
presentAlert(error.localizedDescription)
}
}
}

// MARK: - 已登录会话

@ViewBuilder
private var sessionSection: some View {
if hasSession {
Section("登录会话") {
Button("重新获取门禁列表") { refetchWithSession()}
.disabled(fetching)
Button("退出登录并清除会话", role:.destructive) {
if let session = Keychain.readSession() {
Task { await APIService.logout(session: session)}
}
Keychain.clearSession()
hasSession = false
}
}
}
}

private func refetchWithSession() {
guard let session = Keychain.readSession() else {
hasSession = false
return
}
fetching = true
Task {
defer { fetching = false}
do {
let doors = try await APIService.fetchEntranceGuardList(session: session)
if doors.isEmpty {
presentAlert("未获取到门禁信息，会话可能已过期，请重新登录获取。")
} else {
handleImported(doors)
}
} catch {
presentAlert("重新获取失败：\(error.localizedDescription)。会话可能已过期，请重新登录获取。")
}
}
}

// MARK: - 抓包凭据导入

private var captureSection: some View {
Section {
TextEditor(text: $captureText)
.frame(minHeight: 80)
.font(.system(.caption, design:.monospaced))
HStack {
Button("从剪贴板粘贴") {
captureText = UIPasteboard.general.string ?? ""
}
Spacer()
Button("导入 HAR 文件") { showFileImporter = true}
}
Button("提取凭据并获取门禁") { importCaptureText(captureText)}
.disabled(fetching || captureText.isEmpty)
if hasCaptureCredentials {
Button("用已保存凭据重新获取") { fetchWithSavedCapture()}
.disabled(fetching)
Button("清除已保存凭据", role:.destructive) {
Keychain.clearCaptureCredentials()
hasCaptureCredentials = false
}
}
} header: {
Text("抓包凭据导入")
} footer: {
Text("粘贴小程序抓包的 HAR/文本，自动提取 openId 与加密串并存入 Keychain。该接口参数未经证实，失败时请改用身份证方式。")
}
}

private func handleCaptureFile(_ result: Result<URL, Error>) {
switch result {
case.success(let url):
let accessed = url.startAccessingSecurityScopedResource()
defer { if accessed { url.stopAccessingSecurityScopedResource()}}
if let data = try? Data(contentsOf: url),
let text = String(data: data, encoding:.utf8) {
captureText = text
importCaptureText(text)
} else {
presentAlert("文件读取失败，请确认是 HAR 或文本文件。")
}
case.failure(let error):
presentAlert("文件导入失败：\(error.localizedDescription)")
}
}

private func importCaptureText(_ text: String) {
guard let credentials = APIService.extractCaptureCredentials(from: text) else {
presentAlert("未提取到凭据：文本中需包含 openId（o 开头）和 148 位以上十六进制加密串，请确认抓包内容完整。")
return
}
Keychain.saveCaptureCredentials(credentials)
hasCaptureCredentials = true
fetchWithCapture(credentials)
}

private func fetchWithSavedCapture() {
guard let credentials = Keychain.readCaptureCredentials() else {
hasCaptureCredentials = false
return
}
fetchWithCapture(credentials)
}

private func fetchWithCapture(_ credentials: Keychain.CaptureCredentials) {
fetching = true
Task {
defer { fetching = false}
do {
let doors = try await APIService.fetchDoorsByCaptureCredentials(credentials)
handleImported(doors)
} catch {
presentAlert(error.localizedDescription)
}
}
}

// MARK: - 备份 / 分享

private var backupSection: some View {
Section("备份与分享") {
Button("复制备份（可勾选）") {
exportSelection = Set(store.current.map { [$0.id]} ?? [])
showExportSheet = true
}
.disabled(store.items.isEmpty)
Button("粘贴导入备份") {
importText = UIPasteboard.general.string ?? ""
showImportSheet = true
}
Button("分享当前门禁链接") {
showShareRiskAlert = true
}
.disabled(store.current?.isValid != true)
}
}

private func shareCurrentDoor() {
guard let door = store.current,
let url = BackupCodec.shareURL(for: door) else {
presentAlert("生成分享链接失败，请确认当前门禁参数完整。")
return
}
shareItems = [url.absoluteString]
showShareSheet = true
}

private var importSheet: some View {
NavigationView {
VStack {
TextEditor(text: $importText)
.font(.system(.body, design:.monospaced))
.border(Color(.separator))
Text("粘贴备份文本（门禁名称：/MAC：/Key：/蓝牙名称：），支持多套格式。")
.font(.caption)
.foregroundColor(.secondary)
}
.padding()
.navigationTitle("导入备份")
.toolbar {
ToolbarItem(placement:.cancellationAction) {
Button("取消") { showImportSheet = false}
}
ToolbarItem(placement:.confirmationAction) {
Button("导入") {
showImportSheet = false
let doors = BackupCodec.parseBackupText(importText)
if doors.isEmpty {
presentAlert("未识别到有效门禁参数，请确认备份文本格式。")
} else {
handleImported(doors)
}
}
}
}
}
}

private var exportSheet: some View {
NavigationView {
List {
ForEach(store.items) { item in
Button {
if exportSelection.contains(item.id) {
exportSelection.remove(item.id)
} else {
exportSelection.insert(item.id)
}
} label: {
HStack {
Image(systemName: exportSelection.contains(item.id)
? "checkmark.circle.fill" : "circle")
.foregroundColor(.blue)
Text(item.displayName)
.foregroundColor(.primary)
}
}
}
}
.navigationTitle("选择要备份的门禁")
.toolbar {
ToolbarItem(placement:.cancellationAction) {
Button("取消") { showExportSheet = false}
}
ToolbarItem(placement:.confirmationAction) {
Button("复制") {
let selected = store.items.filter { exportSelection.contains($0.id)}
UIPasteboard.general.string = BackupCodec.copyPayloadList(selected)
showExportSheet = false
presentAlert("门禁参数已复制，请妥善保存。")
}
.disabled(exportSelection.isEmpty)
}
}
}
}

// MARK: - 设置

private var settingsSection: some View {
Section("设置") {
Toggle("快速开锁（打开 App 自动开一次）", isOn: $quickUnlockEnabled)
Toggle("自动重发（扫描超时重试）", isOn: $autoRetryEnabled)
if autoRetryEnabled {
Stepper("重发次数：\(autoRetryCount)", value: $autoRetryCount, in: 1...99)
Stepper("扫描超时：\(autoRetryTimeout) 秒", value: $autoRetryTimeout, in: 3...60)
}
Toggle("开锁成功通知", isOn: $notifyEnabled)
.onChange(of: notifyEnabled) { enabled in
if enabled {
UnlockController.requestNotificationAuthorization()
}
}
Toggle("调试日志", isOn: $logEnabled)
}
}

// MARK: - 导入结果处理

private func handleImported(_ doors: [DoorConfig]) {
let result = store.importDoors(doors)
loadCurrentIntoForm()
if result.imported.isEmpty {
presentAlert(result.duplicates > 0
? "已存在相同门禁，已为你选中。"
: "未获取到可导入的门禁信息。")
return
}
pendingBackupText = BackupCodec.copyPayloadList(result.imported)
showBackupReminder = true
}

private func presentAlert(_ message: String) {
alertMessage = message
showAlert = true
}
}
