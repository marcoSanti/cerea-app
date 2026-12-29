import AppKit
import CereaCore
import Network
import UniformTypeIdentifiers
import UserNotifications

/// The app's choices, in the user defaults. Nothing secret.
final class DefaultsPreferences: LivePreferences {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    func string(_ key: String) -> String? { defaults.string(forKey: "live." + key) }
    func set(_ value: String?, forKey key: String) {
        if let value { defaults.set(value, forKey: "live." + key) } else { defaults.removeObject(forKey: "live." + key) }
    }
}

/// What needs the Mac: folders, the browser, files, notifications, sleep and the network.
@MainActor
final class LiveSystem: NSObject, UNUserNotificationCenterDelegate {
    let preferences: any LivePreferences
    let directory: String
    let downloads: String
    /// Pasted pictures, until they are sent.
    let pasted: String
    /// Runs a program with the address in place of the browser (end-to-end runs).
    private let browser: String?
    private(set) var notificationSettings = NotificationSettings()
    private weak var store: MacStore?
    private weak var engine: ChatEngine?
    private weak var computer: (any ComputerHost)?
    private var wasUp = true
    private let monitor = NWPathMonitor()
    private var interfaces: [String] = []
    private var observers: [NSObjectProtocol] = []

    init(dataDirectory: String? = nil, browser: String? = nil, preferences: (any LivePreferences)? = nil) {
        let files = FileManager.default
        let id = Bundle.main.bundleIdentifier ?? "org.cerea.app.native"
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(id)
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(id)
        directory = dataDirectory ?? support.path
        downloads = dataDirectory.map { $0 + "/downloads" } ?? caches.appendingPathComponent("downloads").path
        pasted = dataDirectory.map { $0 + "/pasted" } ?? caches.appendingPathComponent("pasted").path
        self.browser = browser
        let kept = preferences ?? DefaultsPreferences(.standard)
        self.preferences = kept
        super.init()
        try? files.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Copies made to open a file, and pasted pictures, don't outlive the run that made them.
        try? files.removeItem(atPath: downloads)
        try? files.removeItem(atPath: pasted)
        func on(_ key: String, _ standard: Bool) -> Bool { kept.string(key).map { $0 == "1" } ?? standard }
        // Off until the user turns them on: that is when macOS is asked.
        notificationSettings = NotificationSettings(replies: on("notifyReplies", false), approvals: on("notifyApprovals", false),
                                                    sessions: on("notifySessions", false),
                                                    scheduledRuns: on("notifyScheduledRuns", false),
                                                    backgroundTasks: on("notifyBackgroundTasks", false),
                                                    sound: on("notifySound", true),
                                                    hasSessions: false)
    }

    func start(engine: ChatEngine, store: MacStore, computer: (any ComputerHost)?) {
        self.computer = computer
        self.store = store
        self.engine = engine
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            // Turned off in System Settings since it was asked.
            if notificationSettings.asked {
                UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
                    let blocked = settings.authorizationStatus == .denied
                    Task { @MainActor in self?.store?.notifications.blocked = blocked }
                }
            }
        }
        let center = NotificationCenter.default
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { act() }
            })
        }
        watch(center, NSApplication.didBecomeActiveNotification) { engine.setActive(true) }
        watch(center, NSApplication.didResignActiveNotification) { engine.setActive(false) }
        let workspace = NSWorkspace.shared.notificationCenter
        watch(workspace, NSWorkspace.willSleepNotification) { [weak self] in
            engine.suspend()
            self?.computer?.suspend()
        }
        watch(workspace, NSWorkspace.didWakeNotification) { [weak self] in
            engine.resume()
            self?.computer?.resume()
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            let names = path.availableInterfaces.map(\.name)
            Task { @MainActor in
                guard let self else { return }
                let changed = !self.interfaces.isEmpty && self.interfaces != names
                self.interfaces = names
                engine.setNetwork(up: up)
                // Another network: the old streams are dead. Asleep, the wake does it.
                if up && changed { engine.networkChanged() }
                // This computer's connection also wants to know that the network is back.
                if up && (changed || !self.wasUp) { self.computer?.networkChanged() }
                self.wasUp = up
            }
        }
        monitor.start(queue: DispatchQueue(label: "org.cerea.network"))
    }

    // MARK: Browser and links

    func openBrowser(_ url: URL) {
        #if DEBUG
        if let browser {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: browser)
            process.arguments = [url.absoluteString]
            try? process.run()
            return
        }
        #endif
        NSWorkspace.shared.open(url)
    }

    func openLink(_ url: URL) { NSWorkspace.shared.open(url) }

    func openSystemNotifications() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Files

    /// Each file with its type.
    func typed(_ urls: [URL]) -> [(url: URL, type: String)] {
        urls.map {
            ($0, UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
        }
    }

    /// A pasted picture, as a file only this user reads.
    func temporaryFile(_ data: Data, name: String) -> URL? {
        let folder = URL(fileURLWithPath: pasted).appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = folder.appendingPathComponent(ChatEngine.fileName(name))
            try data.write(to: url)
            return url
        } catch { return nil }
    }

    /// Opened only when its kind runs nothing; anything else is shown in the Finder.
    static let opens: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "pdf", "txt", "md",
                                             "csv", "json", "docx", "xlsx", "pptx", "odt", "ods", "odp", "mp3", "m4a",
                                             "wav", "mp4", "mov"]

    /// Marks a file as downloaded, so that macOS checks it before anything runs it.
    static func quarantine(_ url: URL) throws {
        var file = url
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        try file.setResourceValues(values)
    }

    func open(_ url: URL) { Self.openDownloaded(url) }

    static func openDownloaded(_ url: URL) {
        if opens.contains(url.pathExtension.lowercased()) { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func chooseSave(_ name: String, then: @escaping @MainActor (URL) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url { MainActor.assumeIsolated { then(url) } }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    // MARK: A server that does not answer

    /// Tells a certificate the Mac doesn't trust from a server that isn't there.
    nonisolated static func diagnose(_ typed: String) async -> LiveSetupProblem? {
        let text = typed.contains("://") ? typed : "https://" + typed
        guard let url = URL(string: text), url.scheme == "https" else { return nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        do {
            _ = try await session.data(for: request)
            return nil
        } catch let error as URLError {
            switch error.code {
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid:
                return .badCertificate
            default: return nil
            }
        } catch { return nil }
    }

    // MARK: Notifications

    /// Keeps the choices, and asks macOS when one is first turned on.
    func save(_ settings: NotificationSettings, blocked: @escaping @MainActor (Bool) -> Void) {
        let before = notificationSettings
        notificationSettings = settings
        preferences.set(settings.replies ? "1" : "0", forKey: "notifyReplies")
        preferences.set(settings.approvals ? "1" : "0", forKey: "notifyApprovals")
        preferences.set(settings.sessions ? "1" : "0", forKey: "notifySessions")
        preferences.set(settings.scheduledRuns ? "1" : "0", forKey: "notifyScheduledRuns")
        preferences.set(settings.backgroundTasks ? "1" : "0", forKey: "notifyBackgroundTasks")
        preferences.set(settings.sound ? "1" : "0", forKey: "notifySound")
        guard (settings.replies && !before.replies) || (settings.approvals && !before.approvals)
                || (settings.sessions && !before.sessions) || (settings.scheduledRuns && !before.scheduledRuns)
                || (settings.backgroundTasks && !before.backgroundTasks) else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in blocked(!granted) }
        }
    }

    func post(_ notification: LiveNotification) {
        let session = notification.agent != nil
        let asBefore = session ? notificationSettings.sessions : notificationSettings.replies
        let wanted: Bool
        if notification.kind == .approval {
            wanted = notificationSettings.approvals
        } else if notification.task != nil {
            wanted = notificationSettings.backgroundTasks
        } else if notification.schedule != nil {
            // A run that answered is also a reply, or a session that finished.
            let happened = notification.kind == .reply || notification.kind == .failed
            wanted = notificationSettings.scheduledRuns || (happened && asBefore)
        } else {
            wanted = asBefore
        }
        guard wanted else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title.isEmpty ? (session ? L("New Session") : L("New Chat")) : notification.title
        let scheduled = notification.schedule != nil, task = notification.task != nil
        content.body = switch notification.kind {
        case .reply:
            task ? L("A background task finished.") : scheduled
                ? (session ? L("The scheduled run finished.") : L("The scheduled chat has answered."))
                : session ? L("The agent has finished.") : L("A reply is ready.")
        case .failed:
            task ? L("A background task failed.") : scheduled ? L("The scheduled run failed.")
                : session ? L("The agent stopped with an error.") : L("The reply failed.")
        case .approval: L("Waiting for your answer.")
        case .missed: L("A scheduled run was missed: the computer was offline.")
        case .noAccess: L("A scheduled run was skipped: sign in again.")
        }
        if notificationSettings.sound { content.sound = .default }
        var info = ["chat": notification.chatID, "account": notification.account]
        var identifier = notification.chatID
        if let agent = notification.agent {
            info["computer"] = agent.computer
            info["agent"] = agent.agent
            identifier = agent.computer + "/" + agent.agent
        }
        // A task's news doesn't replace its chat's reply.
        if let id = notification.task { identifier = "task/" + id }
        if let name = notification.schedule, identifier.isEmpty { identifier = "schedule/" + name }
        content.userInfo = info
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// Asks for the permission first where that has not been done.
    func test() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let sound = notificationSettings.sound, title = L("Cerea"), body = L("Notifications are working.")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if sound { content.sound = .default }
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "test", content: content, trigger: nil))
        }
    }

    /// What was said about the account that is left goes from the screen.
    func forgetNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let chat = info["chat"] as? String, let account = info["account"] as? String else { return }
        var session: AgentRef?
        if let computer = info["computer"] as? String, let agent = info["agent"] as? String {
            session = AgentRef(computer: computer, agent: agent)
        }
        let target = session
        await MainActor.run {
            // Another account's chat: nothing to show.
            guard account == engine?.accountKey else { return }
            MacDelegate.showMain()
            NSApp.activate()
            if let target { store?.openSession(target) }
            // Only a run that did not happen has nowhere else to go.
            else if chat.isEmpty { store?.openSchedules { $0.showList() } }
            else { store?.select(chat) }
        }
    }

    // The engine only posts when the user isn't looking at that chat, so show it even in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
