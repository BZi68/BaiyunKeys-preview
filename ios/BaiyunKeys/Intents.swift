import AppIntents
import Foundation

/// 快捷指令里可选的门禁实体。
struct DoorEntity: AppEntity {
    var id: String
    var name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "门禁")
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    static var defaultQuery = DoorEntityQuery()
}

struct DoorEntityQuery: EntityQuery {
    @MainActor
    private func allEntities() -> [DoorEntity] {
        DoorStore.shared.items.map { DoorEntity(id: $0.id, name: $0.displayName) }
    }

    func entities(for identifiers: [String]) async throws -> [DoorEntity] {
        let all = await allEntities()
        return all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [DoorEntity] {
        await allEntities()
    }
}

/// 快捷指令开门：不选门禁时开当前门禁，后台执行并返回结果。
struct UnlockDoorIntent: AppIntent {
    static var title: LocalizedStringResource = "开门"
    static var description = IntentDescription("用蓝牙打开门禁，不打开 App。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "门禁")
    var door: DoorEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("打开 \(\.$door)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target: DoorConfig? = await MainActor.run {
            if let door {
                return DoorStore.shared.items.first { $0.id == door.id }
            }
            return DoorStore.shared.current
        }
        guard let target else {
            return .result(dialog: "还没有配置门禁，请先打开 App 添加。")
        }
        do {
            // 带整体超时，避免快捷指令长时间挂起
            let message = try await withTimeout(seconds: 40) {
                try await UnlockController.shared.unlock(door: target)
            }
            return .result(dialog: "\(target.displayName)：\(message)")
        } catch {
            return .result(dialog: "开门失败：\(error.localizedDescription)")
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw UnlockError.ackTimeout
            }
            guard let result = try await group.next() else {
                throw UnlockError.ackTimeout
            }
            group.cancelAll()
            return result
        }
    }
}

struct BaiyunKeysShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: UnlockDoorIntent(),
            phrases: [
                "用\(.applicationName)开门",
                "\(.applicationName)开门",
                "用\(.applicationName)打开门禁"
            ],
            shortTitle: "开门",
            systemImageName: "lock.open.fill"
        )
    }
}
