import Foundation

@MainActor
final class EditorUndo {
    private weak var manager: UndoManager?
    private var transactionActive = false
    private var transactionGroupOpened = false
    var onActionWillBegin: (() -> Void)?
    var onActionCommitted: ((String) -> Void)?
    var onUndo: ((String) -> Void)?
    var onRedo: ((String) -> Void)?
    private var observers: [NSObjectProtocol] = []

    func attach(_ manager: UndoManager?) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        self.manager = manager
        guard let manager else { return }
        observe(.NSUndoManagerWillUndoChange, manager) { $0.onActionWillBegin?() }
        observe(.NSUndoManagerWillRedoChange, manager) { $0.onActionWillBegin?() }
        observe(.NSUndoManagerDidUndoChange, manager) { $0.onUndo?($0.manager?.redoActionName ?? "") }
        observe(.NSUndoManagerDidRedoChange, manager) { $0.onRedo?($0.manager?.undoActionName ?? "") }
    }

    /// Undo notifications post synchronously on the main thread, inside whatever tool call triggered them.
    private func observe(_ name: Notification.Name, _ manager: UndoManager, _ body: @escaping @MainActor @Sendable (EditorUndo) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: manager, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { body(self) }
            }
        })
    }

    func perform<T>(_ actionName: String, _ work: () throws -> T) rethrows -> T {
        guard let manager, !manager.isUndoing, !manager.isRedoing else {
            return try work()
        }
        guard !transactionActive else { return try work() }
        onActionWillBegin?()

        let initialGroupingLevel = manager.groupingLevel
        // Prevent Foundation from wrapping an explicit editor transaction in an event group.
        let restoresEventGrouping = manager.groupsByEvent && initialGroupingLevel == 0
        if restoresEventGrouping { manager.groupsByEvent = false }
        transactionActive = true
        transactionGroupOpened = false
        defer {
            let groupOpened = transactionGroupOpened
            transactionActive = false
            transactionGroupOpened = false
            if groupOpened {
                manager.setActionName(actionName)
                manager.endUndoGrouping()
                onActionCommitted?(actionName)
            }
            if restoresEventGrouping { manager.groupsByEvent = true }
            assert(manager.groupingLevel == initialGroupingLevel)
        }
        return try work()
    }

    func register<Target: AnyObject>(
        _ actionName: String,
        withTarget target: Target,
        handler: @escaping @MainActor (Target) -> Void
    ) {
        guard let manager, manager.isUndoRegistrationEnabled else { return }
        if !transactionActive, !manager.isUndoing, !manager.isRedoing {
            perform(actionName) { register(actionName, withTarget: target, handler: handler) }
            return
        }
        if transactionActive, !transactionGroupOpened {
            manager.beginUndoGrouping()
            transactionGroupOpened = true
        }
        manager.registerUndo(withTarget: target) { target in handler(target) }
    }

    func withoutRegistration<T>(_ work: () throws -> T) rethrows -> T {
        guard let manager, manager.isUndoRegistrationEnabled else {
            return try work()
        }
        manager.disableUndoRegistration()
        defer { manager.enableUndoRegistration() }
        return try work()
    }

    var isRegistrationEnabled: Bool { manager?.isUndoRegistrationEnabled ?? true }

    func undoLatest() -> String? {
        guard let manager, manager.canUndo else { return nil }
        let actionName = manager.undoActionName
        manager.undo()
        return actionName
    }

    func redoLatest() -> String? {
        guard let manager, manager.canRedo else { return nil }
        let actionName = manager.redoActionName
        manager.redo()
        return actionName
    }

    func removeAllActions<Target: AnyObject>(withTarget target: Target) {
        manager?.removeAllActions(withTarget: target)
    }
}
