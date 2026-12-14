import Foundation
import Observation

/// Cross-platform transient toast payload supporting optional inline action buttons (e.g. Undo).
public struct AppToastState: Equatable {
    public let id: UUID
    public let message: String
    public let actionTitle: String?
    public let action: (@MainActor () -> Void)?

    public init(
        id: UUID = UUID(),
        message: String,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public static func == (lhs: AppToastState, rhs: AppToastState) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.actionTitle == rhs.actionTitle
    }
}

/// Shared `@Observable @MainActor` toast presenter with cancellable auto-dismiss timers.
@Observable
@MainActor
public final class ToastController {
    public var current: AppToastState?
    public var message: String? { current?.message }

    private var clearTask: Task<Void, Never>?

    public init() {}

    public func show(
        _ message: String,
        duration: Double = 3.0,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        let next = AppToastState(message: message, actionTitle: actionTitle, action: action)
        current = next
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            if self?.current?.id == next.id {
                self?.current = nil
            }
        }
    }

    public func dismiss() {
        clearTask?.cancel()
        clearTask = nil
        current = nil
    }
}
