import BackgroundTasks
import Combine
import Security
import UIKit

@MainActor
final class BackgroundRingSync: ObservableObject {
    static let shared = BackgroundRingSync()
    private static let hours = [0, 6, 12, 18]
    static let identifier = Bundle.main.bundleIdentifier! + ".ring-refresh"
    static let overnightIdentifier = Bundle.main.bundleIdentifier! + ".ring-overnight"
    static let continuationIdentifier = Bundle.main.bundleIdentifier! + ".ring-continue"
    private static let preference = "ring.background.enabled"
    private static let overnightPreference = "ring.overnight.enabled"
    private static let overnightAttempt = "ring.overnight.attempt"
    private static let pending = "ring.background.next"
    private static let attempted = "ring.background.attempt"
    private static let completed = "ring.background.finished"
    private static let resultKey = "ring.background.result"
    private static let sourceKey = "ring.background.source"
    private static let connectionIssue = "Bluetooth lost the connection or took too long to connect."

    @Published private(set) var enabled: Bool
    @Published private(set) var overnightEnabled: Bool
    @Published private(set) var next = UserDefaults.standard.object(forKey: pending) as? Date
    @Published private(set) var lastAttempt = UserDefaults.standard.object(forKey: attempted) as? Date
    @Published private(set) var lastSource = UserDefaults.standard.string(forKey: sourceKey)
    let previousRingRead = UserDefaults.standard.object(forKey: "ring.background.success") as? Date
    @Published private(set) var lastResult = UserDefaults.standard.string(forKey: resultKey)
    @Published private(set) var lastSuccess = UserDefaults.standard.object(forKey: completed) as? Date
    @Published private(set) var lastShortcutSyncAt: Date?
    @Published private var refreshIssue: String?
    @Published private var overnightIssue: String?
    var issue: String? { refreshIssue ?? overnightIssue }

    private var registered = false
    private var overnightRegistered = false
    private var continuationRegistered = false
    private var activeTask: BGTask?
    private var shortcutTask: Task<Bool, Error>?
    private var worker: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    private init() {
        let initial = Bundle.main.object(forInfoDictionaryKey: "OpenOuraBackgroundSyncDefault") as? String
        let background = UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? (initial == "YES")
        enabled = background
        overnightEnabled = background && UserDefaults.standard.bool(forKey: Self.overnightPreference)
    }

    func register() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated { self.start(task) }
        }
        overnightRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.overnightIdentifier, using: .main) { task in
            MainActor.assumeIsolated { self.start(task) }
        }
        continuationRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.continuationIdentifier, using: .main) { task in
            MainActor.assumeIsolated { self.start(task) }
        }
        if !registered { refreshIssue = "iOS could not register background sync. Open the app to sync." }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preference)
        if !value {
            overnightEnabled = false
            UserDefaults.standard.removeObject(forKey: Self.overnightPreference)
            cancel()
        }
        prepare()
    }

    func setOvernightEnabled(_ value: Bool) {
        guard enabled, value != overnightEnabled else { return }
        overnightEnabled = value
        UserDefaults.standard.set(value, forKey: Self.overnightPreference)
        if !value {
            cancelOvernight()
        } else if Keychain.loadKey() != nil {
            submitOvernight(at: Date())
        } else {
            overnightIssue = "Pair your ring to use overnight sync."
        }
    }

    var due: Bool {
        enabled && next.map { $0 <= Date() } == true
    }

    func prepare() {
        guard registered, WorkCoordinator.shared.available else { return }
        let status = Keychain.setBackgroundAccess(enabled)
        if status == errSecItemNotFound {
            cancel()
            refreshIssue = enabled ? "Pair your ring to use background sync." : nil
            return
        }
        guard status == errSecSuccess else {
            refreshIssue = "Could not update key access. Unlock this iPhone and open the app again."
            dlog("background", "Keychain update failed with status \(status).")
            return
        }
        refreshIssue = nil
        guard enabled else { return }
        let now = Date()
        submitNext(after: now)
        if overnightEnabled { submitOvernight(at: now) }
    }

    static func nextDate(after date: Date, calendar: Calendar) -> Date? {
        hours.compactMap { hour in
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: 0, second: 0),
                              matchingPolicy: .strict, repeatedTimePolicy: .first)
        }.min()
    }

    private func submitNext(after now: Date) {
        guard let date = Self.nextDate(after: now, calendar: .autoupdatingCurrent) else {
            refreshIssue = "Could not calculate the next sync time. Check Date & Time in Settings."
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
            next = date
            UserDefaults.standard.set(date, forKey: Self.pending)
            refreshIssue = UIApplication.shared.backgroundRefreshStatus == .available
                ? nil : "Background refresh is unavailable. Check Settings and Low Power Mode."
        } catch {
            next = nil
            UserDefaults.standard.removeObject(forKey: Self.pending)
            refreshIssue = "iOS could not schedule sync. Check Background App Refresh in Settings."
            dlog("background", "Could not schedule sync: \(error)")
        }
    }

    static func isOvernight(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 22 || hour < 6
    }

    static func overnightRequest(now: Date, lastAttempt: Date?, calendar: Calendar) -> BGProcessingTaskRequest? {
        var date = now
        if let lastAttempt, lastAttempt <= now {
            date = max(now, lastAttempt.addingTimeInterval(45 * 60))
        }
        if !isOvernight(date, calendar: calendar) {
            let start = DateComponents(hour: 22, minute: 0, second: 0)
            guard let next = calendar.nextDate(after: date, matching: start, matchingPolicy: .nextTime) else { return nil }
            date = next
        }
        let request = BGProcessingTaskRequest(identifier: overnightIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = date
        return request
    }

    private func submitOvernight(at now: Date) {
        let last = UserDefaults.standard.object(forKey: Self.overnightAttempt) as? Date
        guard overnightRegistered,
              let request = Self.overnightRequest(now: now, lastAttempt: last, calendar: .autoupdatingCurrent) else {
            overnightIssue = "Could not prepare overnight sync. Open the app to sync."
            return
        }
        do {
            try BGTaskScheduler.shared.submit(request)
            overnightIssue = nil
        } catch {
            overnightIssue = "iOS could not schedule overnight sync. Check Background App Refresh in Settings."
            dlog("background", "Could not schedule overnight sync: \(error)")
        }
    }

    static func continuationRequest(after attempt: Date) -> BGProcessingTaskRequest {
        let request = BGProcessingTaskRequest(identifier: continuationIdentifier)
        request.requiresExternalPower = false
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = attempt.addingTimeInterval(60)
        return request
    }

    private func requestContinuation(reason: String) {
        guard enabled else { return }
        guard continuationRegistered else {
            recordResult("\(reason) Open the app near the ring to finish syncing.")
            return
        }
        do {
            try BGTaskScheduler.shared.submit(Self.continuationRequest(after: Date()))
            recordResult("\(reason) Open Oura asked iOS for one more attempt.")
        } catch {
            dlog("background", "iOS rejected the request to continue the transfer. \(error)")
            recordResult("\(reason) iOS could not schedule another attempt. Open the app near the ring.")
        }
    }

    func cancelContinuation() {
        guard continuationRegistered else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.continuationIdentifier)
    }

    private func cancelOvernight() {
        if let task = activeTask, task.identifier == Self.overnightIdentifier { stop(task) }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.overnightIdentifier)
        overnightIssue = nil
    }

    func cancel() {
        cancelOvernight()
        if let task = activeTask { stop(task) }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        cancelContinuation()
        next = nil
        UserDefaults.standard.removeObject(forKey: Self.pending)
    }

    private func start(_ task: BGTask) {
        let overnight = task.identifier == Self.overnightIdentifier
        let scheduled = task.identifier == Self.identifier
        guard enabled, !overnight || overnightEnabled else {
            task.setTaskCompleted(success: false)
            return
        }
        let now = Date()
        if overnight {
            let inWindow = Self.isOvernight(now, calendar: .autoupdatingCurrent)
            if inWindow { UserDefaults.standard.set(now, forKey: Self.overnightAttempt) }
            submitOvernight(at: now)
            guard inWindow else {
                task.setTaskCompleted(success: true)
                return
            }
        } else if scheduled {
            submitNext(after: now)
        }
        // iOS can deliver several requests together. Use one ring connection.
        guard activeTask == nil, shortcutTask == nil else {
            task.setTaskCompleted(success: false)
            return
        }
        activeTask = task
        let source = overnight ? "Overnight sync" : "Continue transfer"
        beginAttempt(at: now, source: scheduled ? "Scheduled sync" : source)
        task.expirationHandler = { [weak task] in
            Task { @MainActor in
                if let task { self.stop(task) }
            }
        }
        if scheduled {
            deadline = Task {
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                self.stop(task)
            }
        }
        worker = Task {
            guard !Task.isCancelled else { return }
            let success = await self.refresh(task)
            self.finish(task, success: success)
        }
    }

    private func beginAttempt(at date: Date, source: String) {
        lastAttempt = date
        UserDefaults.standard.set(date, forKey: Self.attempted)
        lastSource = source
        UserDefaults.standard.set(source, forKey: Self.sourceKey)
        dlog("background", "\(source) started.")
        recordResult("Sync started. If it does not finish, open the app near the ring.")
    }

    private func recordResult(_ message: String) {
        lastResult = message
        UserDefaults.standard.set(message, forKey: Self.resultKey)
        dlog("background", message)
    }

    private func completeTransfer(exported: Bool) {
        guard exported else {
            recordResult("The ring synced. Open the app to retry the Apple Health export.")
            return
        }
        lastSuccess = Date()
        UserDefaults.standard.set(lastSuccess, forKey: Self.completed)
        recordResult(HealthExport.shared.enabled
            ? "Ring sync finished. Apple Health reported no export error. Open the app to check earlier entries."
            : "Ring sync finished. Apple Health export is off.")
    }

    private func refresh(_ task: BGTask) async -> Bool {
        let ring = RingSync.shared
        guard !ring.busy else {
            recordResult("Another sync was active. Check the last sync time.")
            return false
        }
        guard ring.hasSavedPeripheral, let key = Keychain.loadKey() else {
            recordResult("The paired ring was unavailable. Unlock this iPhone and sync in Open Oura.")
            return false
        }
        let scheduled = task.identifier == Self.identifier
        let report = await ring.run(keyHex: key, source: scheduled ? .background : .processing)
        guard activeTask === task, !Task.isCancelled else { return false }
        guard report != nil else {
            if scheduled && ring.connectionInterrupted {
                requestContinuation(reason: Self.connectionIssue)
            } else {
                recordResult("Ring sync failed. Check Bluetooth and keep the ring near this iPhone.")
            }
            return false
        }
        let complete = await exportToHealth { self.activeTask === task }
        guard activeTask === task, !Task.isCancelled else { return false }
        completeTransfer(exported: complete)
        return complete
    }

    enum ShortcutError: LocalizedError, Equatable {
        case locked, busy, unpaired, failed, interrupted

        var errorDescription: String? {
            switch self {
            case .locked: return "Unlock your iPhone and try again."
            case .busy: return "A sync is already running. Try again later."
            case .unpaired: return "Sync your ring in Open Oura before you use this shortcut."
            case .failed: return "Sync failed. Keep the ring close and try again when Open Oura is idle."
            case .interrupted: return "Sync stopped. Unlock your iPhone and return to Open Oura to finish."
            }
        }
    }

    static func checkShortcutAccess(unlocked: Bool, backgroundEnabled: Bool, busy: Bool, hasRing: Bool) throws {
        guard unlocked || backgroundEnabled else { throw ShortcutError.locked }
        guard !busy else { throw ShortcutError.busy }
        guard hasRing else { throw ShortcutError.unpaired }
    }

    func syncFromShortcut() async throws -> Bool {
        try Task.checkCancellation()
        let ring = RingSync.shared
        try Self.checkShortcutAccess(unlocked: UIApplication.shared.isProtectedDataAvailable,
                                     backgroundEnabled: enabled, busy: ring.busy || activeTask != nil || shortcutTask != nil,
                                     hasRing: ring.hasSavedPeripheral)
        beginAttempt(at: Date(), source: "Sync Ring shortcut")
        let work = Task {
            try Task.checkCancellation()
            guard let key = Keychain.loadKey() else {
                throw UIApplication.shared.isProtectedDataAvailable ? ShortcutError.unpaired : ShortcutError.locked
            }
            // The background transfer accepts only the saved ring and never changes the schedule or pairing key.
            guard await ring.run(keyHex: key, source: .background) != nil else {
                try Task.checkCancellation()
                throw ShortcutError.failed
            }
            defer { self.lastShortcutSyncAt = ring.lastSuccessfulSyncAt }
            let complete = await self.exportToHealth {
                self.shortcutTask?.isCancelled == false && (self.enabled || UIApplication.shared.isProtectedDataAvailable)
            }
            try Task.checkCancellation()
            self.completeTransfer(exported: complete)
            return complete
        }
        shortcutTask = work
        let lock = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if !self.enabled { work.cancel() }
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            work.cancel()
        }
        defer {
            NotificationCenter.default.removeObserver(lock)
            timeout.cancel()
            shortcutTask = nil
        }
        do {
            return try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
        } catch is CancellationError {
            recordResult("The shortcut stopped. Open the app to finish syncing.")
            try Task.checkCancellation()
            if ring.hasIncompleteSync { requestContinuation(reason: "The shortcut ran out of time.") }
            throw ShortcutError.interrupted
        } catch {
            if enabled, (error as? ShortcutError) == .failed, ring.connectionInterrupted {
                requestContinuation(reason: Self.connectionIssue)
            } else {
                recordResult(error.localizedDescription)
            }
            throw error
        }
    }

    private func exportToHealth(isActive: @escaping @MainActor () -> Bool) async -> Bool {
        guard HealthExport.shared.enabled else { return true }
        guard await WorkGate.shared.tryAcquire() else { return false }
        guard !Task.isCancelled else {
            await WorkGate.shared.release()
            return false
        }
        let summary = await Task.detached(priority: .utility) { Core.base() }.value
        await WorkGate.shared.release()
        guard !Task.isCancelled, summary.error == nil else { return false }
        return await HealthExport.shared.pushInBackground(summary, isActive: isActive)
    }

    private func stop(_ task: BGTask) {
        guard activeTask === task else { return }
        recordResult("Background time ended. Open the app to finish syncing.")
        worker?.cancel()
        if RingSync.shared.backgroundRun {
            RingSync.shared.pause()
            if task.identifier == Self.identifier { requestContinuation(reason: "Background time ended during the transfer.") }
        }
        finish(task, success: false)
    }

    private func finish(_ task: BGTask, success: Bool) {
        guard activeTask === task else { return }
        activeTask = nil
        deadline?.cancel()
        deadline = nil
        worker = nil
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
    }
}
