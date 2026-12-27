import AppKit
import SwiftUI
import UserNotifications
import OSLog
import MetricKit
import Sparkle
import GhosttyKit
import GhosttiesCore

class AppDelegate: NSObject,
                    ObservableObject,
                    NSApplicationDelegate,
                    UNUserNotificationCenterDelegate,
                    GhosttyAppDelegate,
                    MXMetricManagerSubscriber {
    // The application logger. We should probably move this at some point to a dedicated
    // class/struct but for now it lives here! 🤷‍♂️
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: AppDelegate.self)
    )

    enum Appearance {
        case system
        case light
        case dark

        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    /// Various menu items so that we can programmatically sync the keyboard shortcut with the Ghostty config
    @IBOutlet private var menuAbout: NSMenuItem?
    @IBOutlet private var menuServices: NSMenu?
    @IBOutlet private var menuCheckForUpdates: NSMenuItem?
    @IBOutlet private var menuOpenConfig: NSMenuItem?
    @IBOutlet private var menuReloadConfig: NSMenuItem?
    @IBOutlet private var menuSecureInput: NSMenuItem?
    @IBOutlet private var menuQuit: NSMenuItem?

    @IBOutlet private var menuNewWindow: NSMenuItem?
    @IBOutlet private var menuNewTab: NSMenuItem?
    @IBOutlet private var menuSplitRight: NSMenuItem?
    @IBOutlet private var menuSplitLeft: NSMenuItem?
    @IBOutlet private var menuSplitDown: NSMenuItem?
    @IBOutlet private var menuSplitUp: NSMenuItem?
    @IBOutlet private var menuClose: NSMenuItem?
    @IBOutlet private var menuCloseTab: NSMenuItem?
    @IBOutlet private var menuCloseWindow: NSMenuItem?
    @IBOutlet private var menuCloseAllWindows: NSMenuItem?

    @IBOutlet private var menuUndo: NSMenuItem?
    @IBOutlet private var menuRedo: NSMenuItem?
    @IBOutlet private var menuCopy: NSMenuItem?
    @IBOutlet private var menuPaste: NSMenuItem?
    @IBOutlet private var menuPasteSelection: NSMenuItem?
    @IBOutlet private var menuSelectAll: NSMenuItem?
    @IBOutlet private var menuFindParent: NSMenuItem?
    @IBOutlet private var menuFind: NSMenuItem?
    @IBOutlet private var menuSelectionForFind: NSMenuItem?
    @IBOutlet private var menuScrollToSelection: NSMenuItem?
    @IBOutlet private var menuFindNext: NSMenuItem?
    @IBOutlet private var menuFindPrevious: NSMenuItem?
    @IBOutlet private var menuHideFindBar: NSMenuItem?

    @IBOutlet private var menuToggleVisibility: NSMenuItem?
    @IBOutlet private var menuToggleFullScreen: NSMenuItem?
    @IBOutlet private var menuBringAllToFront: NSMenuItem?
    @IBOutlet private var menuZoomSplit: NSMenuItem?
    @IBOutlet private var menuPreviousSplit: NSMenuItem?
    @IBOutlet private var menuNextSplit: NSMenuItem?
    @IBOutlet private var menuSelectSplitAbove: NSMenuItem?
    @IBOutlet private var menuSelectSplitBelow: NSMenuItem?
    @IBOutlet private var menuSelectSplitLeft: NSMenuItem?
    @IBOutlet private var menuSelectSplitRight: NSMenuItem?
    @IBOutlet private var menuReturnToDefaultSize: NSMenuItem?
    @IBOutlet private var menuFloatOnTop: NSMenuItem?
    @IBOutlet private var menuUseAsDefault: NSMenuItem?
    @IBOutlet private var menuSetAsDefaultTerminal: NSMenuItem?

    @IBOutlet private var menuIncreaseFontSize: NSMenuItem?
    @IBOutlet private var menuDecreaseFontSize: NSMenuItem?
    @IBOutlet private var menuResetFontSize: NSMenuItem?
    @IBOutlet private var menuChangeTitle: NSMenuItem?
    @IBOutlet private var menuChangeTabTitle: NSMenuItem?
    @IBOutlet private var menuReadonly: NSMenuItem?
    @IBOutlet private var menuQuickTerminal: NSMenuItem?
    @IBOutlet private var menuTerminalInspector: NSMenuItem?
    @IBOutlet private var menuCommandPalette: NSMenuItem?

    @IBOutlet private var menuEqualizeSplits: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerUp: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerDown: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerLeft: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerRight: NSMenuItem?

    /// The dock menu
    private var dockMenu: NSMenu = NSMenu()

    /// This is only true before application has become active.
    private var applicationHasBecomeActive: Bool = false

    /// This is set in applicationDidFinishLaunching with the system uptime so we can determine the
    /// seconds since the process was launched.
    private var applicationLaunchTime: TimeInterval = 0

    /// AppKit treats positional command-line arguments as documents to open. This
    /// filter consumes the corresponding open-file events for arguments following
    /// `-e`. It is initialized lazily because most launches never open a file.
    private lazy var commandLineOpenFileFilter = CommandLineOpenFileFilter(
        arguments: CommandLine.arguments,
        workingDirectory: FileManager.default.currentDirectoryPath,
        fileExists: { FileManager.default.fileExists(atPath: $0) }
    )

    /// This is the current configuration from the Ghostty configuration that we need.
    private var derivedConfig: DerivedConfig = DerivedConfig()

    /// The application appearance selected for this session.
    private(set) var appearanceOverride: Appearance?

    /// The ghostty global state. Only one per process.
    ///
    /// Lazy so it isn't constructed during AppDelegate property init (which
    /// fires before any `applicationWillFinishLaunching` hook can run). Under
    /// XCTest the launch hooks short-circuit before anyone reads `ghostty`,
    /// so the heavy `Ghostty.App(configPath:)` work — which in turn touches
    /// libghostty global state — never runs in headless CI test hosts. The
    /// `applicationDidFinishLaunching` hook wires the delegate after first
    /// access on real launches.
    lazy var ghostty: Ghostty.App = {
#if DEBUG
        let app = Ghostty.App(configPath: ProcessInfo.processInfo.environment["GHOSTTY_CONFIG_PATH"])
#else
        let app = Ghostty.App()
#endif
        app.delegate = self
        return app
    }()

    /// The global undo manager for app-level state such as window restoration.
    lazy var undoManager = ExpiringUndoManager()

    /// The current state of the quick terminal.
    private var quickTerminalControllerState: QuickTerminalState = .uninitialized

    /// Whether the quick terminal has already been initialized.
    var quickControllerInitialized: Bool {
        if case .initialized = quickTerminalControllerState {
            return true
        }
        return false
    }

    /// Our quick terminal. This starts out uninitialized and only initializes if used.
    var quickController: QuickTerminalController {
        switch quickTerminalControllerState {
        case .initialized(let controller):
            return controller

        case .pendingRestore(let state):
            let controller = QuickTerminalController(
                ghostty,
                position: derivedConfig.quickTerminalPosition,
                baseConfig: state.baseConfig,
                restorationState: state
            )
            quickTerminalControllerState = .initialized(controller)
            return controller

        case .uninitialized:
            let controller = QuickTerminalController(
                ghostty,
                position: derivedConfig.quickTerminalPosition,
                restorationState: nil
            )
            quickTerminalControllerState = .initialized(controller)
            return controller
        }
    }

    /// Manages updates
    ///
    /// Lazy so Sparkle's `SPUUpdater` isn't constructed during property init.
    /// Under XCTest the launch hooks short-circuit before anyone reads
    /// `updateController`; without the lazy guard, Sparkle's init touches
    /// `Bundle.main` / appcast machinery that blocks the main thread long
    /// enough to make headless XCTest hosts hang waiting for the test
    /// connection.
    lazy var updateController = UpdateController()
    var updateViewModel: UpdateViewModel {
        updateController.viewModel
    }

    /// Menu bar status indicator showing aggregate agent session state.
    private var menuBarController: MenuBarController?

    /// The elapsed time since the process was started
    var timeSinceLaunch: TimeInterval {
        return ProcessInfo.processInfo.systemUptime - applicationLaunchTime
    }

    /// Tracks the windows that we hid for toggleVisibility.
    private(set) var hiddenState: ToggleVisibilityState?

    /// The observer for the app appearance.
    private var appearanceObserver: NSKeyValueObservation?

    /// Signals
    private var signals: [DispatchSourceSignal] = []

    private let appIconUpdater = AppIconUpdater()

    @MainActor private lazy var menuShortcutManager = Ghostty.MenuShortcutManager()

    // MARK: - NSApplicationDelegate

    /// True when the process was launched as an XCTest host. Set once in
    /// `applicationWillFinishLaunching` so both launch hooks agree.
    ///
    /// When true we short-circuit all app startup work (Sparkle, GhosttyKit init,
    /// menu setup, AppKit event monitors, color-scheme observer, notifications).
    /// Our app-hosted unit tests (`TaskModelTests`, `TaskFileWatcherTests`) only
    /// exercise `@testable import Ghostty` types — `TaskFixtureParser`, `TaskStore`,
    /// `TaskFileWatcher` — none of which touch `NSApp`, `ghostty.app`, menus, or
    /// update machinery. Skipping startup lets headless CI runners launch the test
    /// host fast enough to establish the xctest connection. Without this guard
    /// Sparkle's appcast fetch (or one of the other AppKit observers) blocks the
    /// main thread long enough for xcodebuild to give up with "test runner hung
    /// before establishing connection."
    private var isRunningUnderXCTest: Bool = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        isRunningUnderXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isRunningUnderXCTest {
            return
        }

        #if DEBUG
        // Before anything (window restoration included) loads the config,
        // so a capture's pick is in the first one.
        CaptureFixture.applyThemePicks()
        if
            let suite = UserDefaults.ghosttySuite,
            let clear = ProcessInfo.processInfo.environment["GHOSTTY_CLEAR_USER_DEFAULTS"],
            (clear as NSString).boolValue {
            UserDefaults.ghostty.removePersistentDomain(forName: suite)
        }
        #endif
        UserDefaults.ghostty.register(defaults: [
            // Disable the automatic full screen menu item because we handle
            // it manually.
            "NSFullScreenMenuItemEverywhere": false,

            // On macOS 26 RC1, the autofill heuristic controller causes unusable levels
            // of slowdowns and CPU usage in the terminal window under certain [unknown]
            // conditions. We don't know exactly why/how. This disables the full heuristic
            // controller.
            //
            // Practically, this means things like SMS autofill don't work, but that is
            // a desirable behavior to NOT have happen for a terminal, so this is a win.
            // Manual autofill via the `Edit => AutoFill` menu item still work as expected.
            "NSAutoFillHeuristicControllerEnabled": false,

            // Fresh installs land on the project-first sidebar. Existing users
            // keep whatever value they have persisted.
            "ghostties.sidebarViewMode": "projectFirst",
        ])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before the return, so that tests see the Edit menu the app has.
        setupEditMenu()

        if isRunningUnderXCTest {
            return
        }

        let launchSignpost = Perf.signposter.beginInterval("app.didFinishLaunching")

        // System settings overrides
        UserDefaults.ghostty.register(defaults: [
            // Disable this so that repeated key events make it through to our terminal views.
            "ApplePressAndHoldEnabled": false,
        ])

        // Store our start time
        applicationLaunchTime = ProcessInfo.processInfo.systemUptime

        #if DEBUG
        CaptureFixture.applySidebarTabOverride()
        let iconHooks = CaptureFixture.projectIconHooks
        if !iconHooks.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let settings = GhosttiesSettingsWindowController.shared.projects
                for hook in iconHooks {
                    guard let project = settings.store.projects.first(where: { $0.name == hook.projectName }) else { continue }
                    _Concurrency.Task { try? await settings.chooseImage(from: URL(fileURLWithPath: hook.path), for: project.id) }
                }
            }
        }
        if let hook = CaptureFixture.settingsHook {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let settings = GhosttiesSettingsWindowController.shared
                switch hook {
                case .pane(let pane):
                    settings.show(pane: pane)
                case .project(let name):
                    if let project = settings.projects.store.projects.first(where: { $0.name == name }) {
                        settings.show(projectId: project.id)
                    } else {
                        settings.show()
                    }
                }
            }
        }
        // A background capture never activates, so the first window can't
        // wait for `applicationDidBecomeActive` (`CaptureFixture.staysInBackground`).
        if CaptureFixture.staysInBackground {
            CaptureFixture.suppressActivation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, TerminalController.all.isEmpty else { return }
                _ = TerminalController.newWindow(self.ghostty)
            }
        }
        #endif

        #if DEBUG
        // Sidebar dial panel -> floating DialkitmacOS inspector (loopback only).
        if #available(macOS 14, *) {
            SidebarDialInspector.start()
        }
        #endif

        // Sweep stale per-session launcher scripts (>24h old) left behind by
        // crashes or force-quits that skipped normal session teardown. Each
        // script can carry session context, so they shouldn't accumulate.
        DispatchQueue.global(qos: .utility).async {
            SessionCoordinator.sweepStaleLauncherScripts()
            ClaudeStateStore.sweepStale()
        }

        // Warm `ClaudeStateStore.shared` here, at launch, so its filesystem
        // setup (mkdir/stat/chmod) and `DispatchSource` creation happen
        // before any render — not on the first sidebar paint, which calls
        // `ProjectDisclosureRow` → `SessionCoordinator.indicatorState(for:)`
        // → `ClaudeStateStore.shared` before the 1Hz activity timer's first
        // tick. `ClaudeStateStore` is `@MainActor`; hop explicitly rather
        // than relying on this delegate callback's (unannotated) isolation.
        _Concurrency.Task { @MainActor in
            _ = ClaudeStateStore.shared
        }

        // Check if secure input was enabled when we last quit.
        if UserDefaults.ghostty.bool(forKey: "SecureInput") != SecureInput.shared.enabled {
            toggleSecureInput(self)
        }

        // Initial config loading — first access of the lazy `ghostty` var triggers
        // Ghostty.App(configPath:), the heaviest part of cold launch (see reference-ghostty-init-in-tests.md).
        Perf.measure("app.ghosttyConfig") { ghosttyConfigDidChange(config: ghostty.config) }

        // Start our update checker (skip in Debug builds to avoid Sparkle key validation errors).
        #if !DEBUG
        Perf.measure("app.sparkleStart") { updateController.startUpdater() }
        #endif

        // Subscribe for Apple MetricKit daily payloads (cold-launch time, hangs, hitches, CPU).
        MXMetricManager.shared.add(self)

        // Register our service provider. This must happen after everything is initialized.
        NSApp.servicesProvider = ServiceProvider()

        // This registers the Ghostty => Services menu to exist.
        NSApp.servicesMenu = menuServices

        // Setup a local event monitor for app-level keyboard shortcuts. See
        // localEventHandler for more info why.
        _ = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown],
            handler: localEventHandler)

        // Notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(quickTerminalDidChangeVisibility),
            name: .quickTerminalDidChangeVisibility,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyConfigDidChange(_:)),
            name: .ghosttyConfigDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardSelectionDidChange(_:)),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyBellDidRing(_:)),
            name: .ghosttyBellDidRing,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(terminalWindowHasBell(_:)),
            name: .terminalWindowBellDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyNewWindow(_:)),
            name: Ghostty.Notification.ghosttyNewWindow,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyNewTab(_:)),
            name: Ghostty.Notification.ghosttyNewTab,
            object: nil)

        // Configure user notifications
        let actions = [
            UNNotificationAction(identifier: Ghostty.userNotificationActionShow, title: "Show")
        ]

        let center = UNUserNotificationCenter.current()

        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Ghostty.userNotificationCategory,
                actions: actions,
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
        ])
        center.delegate = self

        // Observe our appearance so we can report the correct value to libghostty.
        self.appearanceObserver = NSApplication.shared.observe(
            \.effectiveAppearance,
             options: [.new, .initial]
        ) { [weak self] _, _ in
            self?.applyAppearanceToAllSurfaces(force: false)
        }

        // Setup our menu
        setupMenuImages()
        setupWorkspaceMenuItems()
        setupTaskRowMenuItems()
        #if DEBUG
        setupDebugUpdateMenuItems()
        #endif

        // U8 (SEA-164): ⌘⇧N new-task composer shortcut.
        // Uses a separate local monitor so it never touches MainMenu.xib —
        // adding ⌘N to the menu would collide with Ghostty's `new_window`
        // binding via syncMenuShortcut (D17 / F-004).
        // The monitor returns nil to swallow the event so it does NOT
        // propagate to Ghostty's new_window handler.
        setupNewTaskComposerShortcut()

        // Reclaims ⌘⇧[ / ⌘⇧] for session cycling — see
        // `setupSessionCyclingShortcut()` for why this needs its own monitor
        // (Ghostty's default `previous_tab`/`next_tab` keybinds otherwise win
        // the chord before our "Next/Previous Session" menu items ever fire).
        setupSessionCyclingShortcut()

        // Reclaims ⌘T for "New Session" in project-first workspace mode —
        // see `setupNewSessionShortcut()`.
        setupNewSessionShortcut()
        setupFocusSwapShortcut()

        // Reclaims ⌘W for "Close Session" in project-first workspace mode —
        // see `setupCloseSessionShortcut()`.
        setupCloseSessionShortcut()

        // Reclaims ⌘1-9 for positional session focus in project-first
        // workspace mode — see `setupSessionIndexShortcuts()`.
        setupSessionIndexShortcuts()

        // Setup signal handlers
        setupSignals()

        // Setup the menu bar agent status indicator.
        menuBarController = MenuBarController()
        menuBarController?.setup()

        switch Ghostty.launchSource {
        case .app:
            // Don't have to do anything.
            break

        case .zig_run, .cli:
            // Part of launch services (clicking an app, using `open`, etc.) activates
            // the application and brings it to the front. When using the CLI we don't
            // get this behavior, so we have to do it manually.

            // This never gets called until we click the dock icon. This forces it
            // activate immediately.
            applicationDidBecomeActive(.init(name: NSApplication.didBecomeActiveNotification))

            // We run in the background, this forces us to the front.
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSApp.unhide(nil)
                NSApp.arrangeInFront(nil)
            }
        }

        // After launch returns, so the modal doesn't hold up startup.
        DispatchQueue.main.async { WorkspaceStore.shared.presentLoadFailureAlertIfNeeded() }

        Perf.signposter.endInterval("app.didFinishLaunching", launchSignpost)
    }

    func applicationDidHide(_ notification: Notification) {
        // Keep track of our hidden state to restore properly
        self.hiddenState = .init()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // If we're back manually then clear the hidden state because macOS handles it.
        self.hiddenState = nil

        // First launch stuff
        if !applicationHasBecomeActive {
            applicationHasBecomeActive = true

            // Let's launch our first window. We only do this if we have no other windows. It
            // is possible to have other windows in a few scenarios:
            //   - if we're opening a URL since `application(_:openFile:)` is called before this.
            //   - if we're restoring from persisted state
            if TerminalController.all.isEmpty && derivedConfig.initialWindow {
                undoManager.disableUndoRegistration()
                _ = TerminalController.newWindow(ghostty)
                undoManager.enableUndoRegistration()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return derivedConfig.shouldQuitAfterLastWindowClosed
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let windows = NSApplication.shared.windows
        if windows.isEmpty { return .terminateNow }

        // If we've already accepted to install an update, then we don't need to
        // confirm quit. The user is already expecting the update to happen.
        if updateController.shouldTerminateWithoutWarning {
            return .terminateNow
        }

        // If the user is shutting down, restarting, or logging out, we don't confirm quit.
        why: if let event = NSAppleEventManager.shared().currentAppleEvent {
            // If all Ghostty windows are in the background (i.e. you Cmd-Q from the Cmd-Tab
            // view), then this is null. I don't know why (pun intended) but we have to
            // guard against it.
            guard let keyword = AEKeyword("why?") else { break why }

            if let why = event.attributeDescriptor(forKeyword: keyword) {
                switch why.typeCodeValue {
                case kAEShutDown, kAERestart, kAEReallyLogOut:
                    return .terminateNow

                default:
                    break
                }
            }
        }

        // If our app says we don't need to confirm, we can exit now.
        if !ghostty.needsConfirmQuit { return .terminateNow }

        // We have some visible window. Show an app-wide modal to confirm quitting.
        let alert = NSAlert()
        alert.messageText = "Quit Ghostties?"
        alert.informativeText = "All terminal sessions will be terminated."
        alert.addButton(withTitle: "Close Ghostties")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .terminateNow

        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // We have no notifications we want to persist after death,
        // so remove them all now. In the future we may want to be
        // more selective and only remove surface-targeted notifications.
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()

        #if DEBUG
        CaptureFixture.cleanUpDefaults(fixtureActive: CaptureFixture.isActive)
        #endif
    }

    /// This is called when the application is already open and someone double-clicks the icon
    /// or clicks the dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // If we have visible windows then we allow macOS to do its default behavior
        // of focusing one of them.
        guard !flag else { return true }

        // If we have any windows in our terminal manager we don't do anything.
        // This is possible with flag set to false if there a race where the
        // window is still initializing and is not visible but the user clicked
        // the dock icon.
        guard TerminalController.all.isEmpty else { return true }

        // If the application isn't active yet then we don't want to process
        // this because we're not ready. This happens sometimes in Xcode runs
        // but I haven't seen it happen in releases. I'm unsure why.
        guard applicationHasBecomeActive else { return true }

        if #available(macOS 27.0, *) {
            // It seems that with macOS 27, running an App Intent against an already
            // running app (from Shortcuts, Spotlight, the `shortcuts` CLI, ...)
            // opens the app through LaunchServices in the background before the
            // intent is delivered, which we receive as a reopen event.
            //
            // Ignore reopens from the intents runner unless it asked for us to come to
            // the front to prevent creating two windows (#14107).
            let appIntentsRunnerBundleIdentifiers: Set<String> = [
                "com.apple.WorkflowKit.BackgroundShortcutRunner",
                "com.apple.shortcuts",
                "com.apple.siriactionsd",
            ]

            if let event = NSAppleEventManager.shared().currentAppleEvent,
               let sender = event.senderBundleIdentifier,
               appIntentsRunnerBundleIdentifiers.contains(sender),
               !event.expectsActivation {
                AppDelegate.logger.info("reopen triggered by shortcuts (\(sender)), ignoring...")
                return true
            }
        }

        // No visible windows, open a new one.
        _ = TerminalController.newWindow(ghostty)
        return false
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        // `-e` makes existing path arguments part of the child command, but
        // AppKit also reports those paths as documents to open. Only consume
        // matching command arguments so unrelated Finder or Dock requests work.
        if commandLineOpenFileFilter.shouldIgnore(filename) {
            Self.logger.debug("ignoring command argument open-file event path=\(filename, privacy: .public)")
            return true
        }

        // AppKit can invoke this callback (e.g. opening a file at launch)
        // before `applicationDidFinishLaunching` runs, so that function's
        // `ClaudeStateStore.shared` warm Task hasn't been enqueued yet.
        // Enqueue ours here, before any
        // `TerminalController.newWindow`/`newTab` call below schedules its
        // presentation via `DispatchQueue.main.async` — main-queue FIFO then
        // guarantees the store is warm before the first sidebar paint.
        _Concurrency.Task { @MainActor in
            _ = ClaudeStateStore.shared
        }

        // Ghostty will validate as well but we can avoid creating an entirely new
        // surface by doing our own validation here. We can also show a useful error
        // this way.

        var isDirectory = ObjCBool(true)
        guard FileManager.default.fileExists(atPath: filename, isDirectory: &isDirectory) else { return false }

        // Set to true if confirmation is required before starting up the
        // new terminal.
        var requiresConfirm: Bool = false

        // Initialize the surface config which will be used to create the tab or window for the opened file.
        var config = Ghostty.SurfaceConfiguration()

        if isDirectory.boolValue {
            // When opening a directory, check the configuration to decide
            // whether to open in a new tab or new window.
            config.workingDirectory = filename
        } else {
            // Unconditionally require confirmation in the file execution case.
            // In the future I have ideas about making this more fine-grained if
            // we can not inherit of unsandboxed state. For now, we need to confirm
            // because there is a sandbox escape possible if a sandboxed application
            // somehow is tricked into `open`-ing a non-sandboxed application.
            requiresConfirm = true

            // Refuse to execute a file whose path contains control characters.
            //
            // We run the file by typing its quoted path into the shell (see
            // `initialInput` below). Quoting can't protect against control
            // characters, because they act as keys while being typed. For
            // example, a file named "Foo<Ctrl-U>ls<Return>" erases the quoted
            // path and runs `ls` instead. These characters are also invisible
            // in the confirmation dialog, so the user would be approving a
            // command they can't see. No legitimate file needs them, so we
            // reject the file outright. See
            // `Ghostty.Shell.containsControlCharacters` for more detail.
            guard !Ghostty.Shell.containsControlCharacters(filename) else {
                // `debugDescription` makes the hidden characters visible in the log.
                Self.logger.warning("refusing to execute file with control characters path=\(filename.debugDescription, privacy: .public)")
                let alert = NSAlert()
                alert.messageText = "Cannot Execute File"
                alert.informativeText = "This file's path contains hidden control characters, which could make Ghostty run a different command than the one shown."
                alert.addButton(withTitle: "OK")
                alert.alertStyle = .warning
                alert.runModal()
                return false
            }

            // When opening a file, we want to execute the file. To do this, we
            // don't override the command directly, because it won't load the
            // profile/rc files for the shell, which is super important on macOS
            // due to things like Homebrew. Instead, we set the command to
            // `<filename>; exit` which is what Terminal and iTerm2 do.
            config.initialInput = "\(Ghostty.Shell.quote(filename)); exit\n"

            // For commands executed directly, we want to ensure we wait after exit
            // because in most cases scripts don't block on exit and we don't want
            // the window to just flash closed once complete.
            config.waitAfterCommand = true

            // Set the parent directory to our working directory so that relative
            // paths in scripts work.
            config.workingDirectory = (filename as NSString).deletingLastPathComponent
        }

        if requiresConfirm {
            // Confirmation required. We use an app-wide NSAlert for now. In the future we
            // may want to show this as a sheet on the focused window (especially if we're
            // opening a tab). I'm not sure.
            let alert = NSAlert()
            alert.messageText = "Allow Ghostties to execute \"\(filename)\"?"
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                break

            default:
                return false
            }
        }

        switch ghostty.config.macosDockDropBehavior {
        case .new_tab:
            _ = TerminalController.newTab(
                ghostty,
                from: TerminalController.preferredParent?.window,
                withBaseConfig: config
            )
        case .new_window: _ = TerminalController.newWindow(ghostty, withBaseConfig: config)
        }

        return true
    }

    /// Setup signal handlers
    private func setupSignals() {
        // Register a signal handler for config reloading. It appears that all
        // of this is required. I've commented each line because its a bit unclear.
        // Warning: signal handlers don't work when run via Xcode. They have to be
        // run on a real app bundle.

        // We need to ignore signals we register with makeSignalSource or they
        // don't seem to handle.
        signal(SIGUSR2, SIG_IGN)

        // Make the signal source and register our event handle. We keep a weak
        // ref to ourself so we don't create a retain cycle.
        let sigusr2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        sigusr2.setEventHandler { [weak self] in
            guard let self else { return }
            Ghostty.logger.info("reloading configuration in response to SIGUSR2")
            self.ghostty.reloadConfig()
        }

        // The signal source starts unactivated, so we have to resume it once
        // we setup the event handler.
        sigusr2.resume()

        // We need to keep a strong reference to it so it isn't disabled.
        signals.append(sigusr2)
    }

    /// Gives the Edit menu a Cut and the Mac's own shortcuts.
    private func setupEditMenu() {
        guard let menuCopy, let editMenu = menuCopy.menu else { return }
        let cutItem = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.insertItem(cutItem, at: editMenu.index(of: menuCopy))
        setEditMenuKeys()
    }

    /// Text fields and the browser's pages have no other source of these. They
    /// can't come from the terminal's config: its default copy, paste, undo and
    /// redo keys are `performable`, which a config never reports. The terminal
    /// takes them itself, before the menu (`SurfaceView.performKeyEquivalent`).
    private func setEditMenuKeys() {
        for (item, key) in [(menuUndo, "z"), (menuRedo, "z"), (menuCopy, "c"), (menuPaste, "v"), (menuSelectAll, "a")] {
            item?.keyEquivalent = key
            item?.keyEquivalentModifierMask = item === menuRedo ? [.command, .shift] : .command
        }
    }

    /// Injects programmatic menu items that aren't defined in the XIB.
    /// Called once from applicationDidFinishLaunching after the menu bar exists.
    private func setupWorkspaceMenuItems() {
        // Find the View menu by locating an item we know is there.
        guard let viewMenu = menuToggleFullScreen?.menu else { return }

        // "Toggle Sidebar" — Cmd+S (full width ↔ rail; Dia Browser convention).
        // Terminals have no Save action, so this shortcut is safe to claim.
        // Formerly Cmd+Shift+E with a hidden Cmd+S duplicate for the same
        // action — collapsed to the one visible shortcut (Flow 01 review);
        // Cmd+Shift+E itself is unclaimed, not reassigned.
        let sidebarItem = NSMenuItem(
            title: "Toggle Sidebar",
            action: #selector(TerminalController.toggleWorkspaceSidebar(_:)),
            keyEquivalent: "s"
        )
        sidebarItem.keyEquivalentModifierMask = [.command]
        sidebarItem.setImageIfDesired(systemSymbolName: "sidebar.left")

        // "Close Sidebar" — Cmd+Shift+S: full close ↔ reopen. Any visible
        // mode (pinned/collapsed/overlay) goes to `.closed`; `.closed`
        // reopens to `.pinned`. The hot-zone reveal from `.closed` is
        // unaffected.
        let sidebarCloseItem = NSMenuItem(
            title: "Close Sidebar",
            action: #selector(TerminalController.toggleWorkspaceSidebarFullyClosed(_:)),
            keyEquivalent: "s"
        )
        sidebarCloseItem.keyEquivalentModifierMask = [.command, .shift]
        sidebarCloseItem.setImageIfDesired(systemSymbolName: "sidebar.left")

        // "Toggle Browser" — Cmd+B
        let browserItem = NSMenuItem(
            title: "Toggle Browser",
            action: #selector(TerminalController.toggleWorkspaceBrowser(_:)),
            keyEquivalent: "b"
        )
        browserItem.keyEquivalentModifierMask = [.command]
        browserItem.setImageIfDesired(systemSymbolName: "globe")

        // "Focus Browser" / "Focus Terminal" — ⌥⌘→ / ⌥⌘←. Upstream's
        // `goto_split:right/left` chord; both items grey out unless the swap
        // applies, so the key still reaches the split items. The local
        // monitor in `setupFocusSwapShortcut()` performs it with the browser
        // holding the keys.
        let focusBrowserItem = NSMenuItem(
            title: "Focus Browser",
            action: #selector(TerminalController.focusWorkspaceBrowser(_:)),
            keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        )
        focusBrowserItem.keyEquivalentModifierMask = [.command, .option]
        let focusTerminalItem = NSMenuItem(
            title: "Focus Terminal",
            action: #selector(TerminalController.focusWorkspaceTerminal(_:)),
            keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        )
        focusTerminalItem.keyEquivalentModifierMask = [.command, .option]

        // "Next Session" — Cmd+Shift+]. View-mode-aware: live sessions in
        // project-first mode, task-cycling cursor in task-first mode.
        let nextItem = NSMenuItem(
            title: "Next Session",
            action: #selector(TerminalController.selectNextSession(_:)),
            keyEquivalent: "]"
        )
        nextItem.keyEquivalentModifierMask = [.command, .shift]
        nextItem.setImageIfDesired(systemSymbolName: "chevron.right")

        // "Previous Session" — Cmd+Shift+[
        let prevItem = NSMenuItem(
            title: "Previous Session",
            action: #selector(TerminalController.selectPreviousSession(_:)),
            keyEquivalent: "["
        )
        prevItem.keyEquivalentModifierMask = [.command, .shift]
        prevItem.setImageIfDesired(systemSymbolName: "chevron.left")

        // "Next Project" — Cmd+Ctrl+]. Formerly Cmd+Shift+]; moved to make
        // room for session cycling above.
        let nextProjectItem = NSMenuItem(
            title: "Next Project",
            action: #selector(TerminalController.selectNextProject(_:)),
            keyEquivalent: "]"
        )
        nextProjectItem.keyEquivalentModifierMask = [.command, .control]
        nextProjectItem.setImageIfDesired(systemSymbolName: "chevron.right.2")

        // "Previous Project" — Cmd+Ctrl+[
        let prevProjectItem = NSMenuItem(
            title: "Previous Project",
            action: #selector(TerminalController.selectPreviousProject(_:)),
            keyEquivalent: "["
        )
        prevProjectItem.keyEquivalentModifierMask = [.command, .control]
        prevProjectItem.setImageIfDesired(systemSymbolName: "chevron.left.2")

        // "New Session" — Cmd+T (browser-tab convention). Reclaimed from
        // Ghostty's native `new_tab` in project-first workspace mode by
        // `setupNewSessionShortcut()`'s local event monitor, which fires
        // before AppKit's key-equivalent dispatch ever reaches this menu
        // item or the terminal surface.
        let newSessionItem = NSMenuItem(
            title: "New Session",
            action: #selector(TerminalController.newWorkspaceSession(_:)),
            keyEquivalent: "t"
        )
        newSessionItem.keyEquivalentModifierMask = [.command]
        newSessionItem.setImageIfDesired(systemSymbolName: "plus.rectangle")

        // "New Session (Instant)" — Cmd+Shift+T (Phase 3 of
        // session-creation-unified). Always creates immediately with no UI,
        // ignoring the `ghostties.newSessionOpensComposer` preference
        // entirely — unlike Cmd+T above, which is preference-driven.
        // Promoted from a hidden Cmd+T alias to a visible, distinctly-named
        // item now that Cmd+T can open the composer instead.
        let newSessionItemCmdShiftT = NSMenuItem(
            title: "New Session (Instant)",
            action: #selector(TerminalController.newWorkspaceSessionInstant(_:)),
            keyEquivalent: "t"
        )
        newSessionItemCmdShiftT.keyEquivalentModifierMask = [.command, .shift]

        // "Sidebar View" submenu — radio group for the sidebar views.
        // Tasks is intentionally hidden here (not deleted) — see
        // TerminalController.toggleTaskView(_:) and the
        // `ghostties.sidebarViewMode` defaults escape hatch.
        let projectsSubItem = NSMenuItem(
            title: "Projects",
            action: #selector(TerminalController.showProjectsView(_:)),
            keyEquivalent: "1"
        )
        projectsSubItem.keyEquivalentModifierMask = [.command, .shift]
        projectsSubItem.setImageIfDesired(systemSymbolName: "square.grid.2x2")

        let sessionsSubItem = NSMenuItem(
            title: "Sessions",
            action: #selector(TerminalController.showSessionsView(_:)),
            keyEquivalent: "2"
        )
        sessionsSubItem.keyEquivalentModifierMask = [.command, .shift]
        sessionsSubItem.setImageIfDesired(systemSymbolName: "clock")

        let sidebarViewSubmenu = NSMenu()
        sidebarViewSubmenu.addItem(projectsSubItem)
        sidebarViewSubmenu.addItem(sessionsSubItem)

        let sidebarViewParent = NSMenuItem(title: "Sidebar View", action: nil, keyEquivalent: "")
        sidebarViewParent.submenu = sidebarViewSubmenu
        sidebarViewParent.setImageIfDesired(systemSymbolName: "sidebar.squares.left")

        // Insert workspace group at the top of the View menu.
        viewMenu.insertItem(sidebarItem, at: 0)
        viewMenu.insertItem(sidebarCloseItem, at: 1)
        viewMenu.insertItem(browserItem, at: 2)
        viewMenu.insertItem(focusBrowserItem, at: 3)
        viewMenu.insertItem(focusTerminalItem, at: 4)
        viewMenu.insertItem(nextItem, at: 5)
        viewMenu.insertItem(prevItem, at: 6)
        viewMenu.insertItem(nextProjectItem, at: 7)
        viewMenu.insertItem(prevProjectItem, at: 8)
        viewMenu.insertItem(newSessionItem, at: 9)
        viewMenu.insertItem(newSessionItemCmdShiftT, at: 10)
        viewMenu.insertItem(sidebarViewParent, at: 11)
        viewMenu.insertItem(NSMenuItem.separator(), at: 12)

        // MARK: - Ghostties fork fence (color scheme reaches every surface)
        let refreshAppearanceItem = NSMenuItem(
            title: "Refresh Appearance",
            action: #selector(refreshAppearance(_:)),
            keyEquivalent: ""
        )
        refreshAppearanceItem.target = self
        viewMenu.insertItem(refreshAppearanceItem, at: 13)
        // MARK: - End Ghostties fork fence (color scheme reaches every surface)

        #if DEBUG
        // Directly under "About Ghostties" in the app menu.
        if let aboutItem = menuAbout, let appMenu = aboutItem.menu {
            appMenu.insertItem(makeBuildInfoBadgeToggleMenuItem(), at: appMenu.index(of: aboutItem) + 1)
        }
        #endif
    }

    #if DEBUG
    // MARK: - Dev build-info badge toggle (app menu, DEBUG only)

    /// Builds the "Show Build Info" checkbox item that toggles the same
    /// `buildInfoBadgeStorageKey` `@AppStorage` key `BuildInfoBadgeView`
    /// reads, so the menu checkmark and the on-screen badge always agree.
    private func makeBuildInfoBadgeToggleMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Show Build Info",
            action: #selector(toggleBuildInfoBadge(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }

    /// Flips `buildInfoBadgeStorageKey` in `AppDefaults.store` — the same
    /// store `@AppStorage` in `BuildInfoBadgeView` observes, so the badge
    /// updates immediately with no relaunch required.
    @objc private func toggleBuildInfoBadge(_ sender: NSMenuItem) {
        let current = AppDefaults.store.bool(forKey: buildInfoBadgeStorageKey)
        AppDefaults.store.set(!current, forKey: buildInfoBadgeStorageKey)
    }
    #endif

    // MARK: - DEBUG-only update simulator menu

    #if DEBUG
    /// Builds a top-level "Debug" menu with a "Simulate Update" submenu that drives
    /// UpdateViewModel directly — no Sparkle, no network, no signing required.
    /// Each item maps to an UpdateSimulator scenario by tag (0–8).
    private func setupDebugUpdateMenuItems() {
        // Ordered to match UpdateSimulator cases (tag index == array index below).
        let scenarios: [(title: String, scenario: UpdateSimulator)] = [
            ("Happy Path",              .happyPath),
            ("Not Found",               .notFound),
            ("Error",                   .error),
            ("Slow Download",           .slowDownload),
            ("Permission Request",      .permissionRequest),
            ("Cancel During Download",  .cancelDuringDownload),
            ("Cancel During Checking",  .cancelDuringChecking),
            ("Installing",              .installing),
            ("Auto Update",             .autoUpdate),
        ]

        let simulateSubmenu = NSMenu(title: "Simulate Update")
        for (index, entry) in scenarios.enumerated() {
            let item = NSMenuItem(
                title: entry.title,
                action: #selector(debugSimulateUpdate(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            item.target = self
            simulateSubmenu.addItem(item)
        }

        let simulateParent = NSMenuItem(title: "Simulate Update", action: nil, keyEquivalent: "")
        simulateParent.submenu = simulateSubmenu

        let debugMenu = NSMenu(title: "Debug")
        debugMenu.addItem(simulateParent)

        let debugMenuItem = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        debugMenuItem.submenu = debugMenu

        NSApp.mainMenu?.addItem(debugMenuItem)
    }

    /// Action target for "Simulate Update" menu items.
    /// Dispatches to the correct UpdateSimulator scenario by tag index.
    @objc private func debugSimulateUpdate(_ sender: NSMenuItem) {
        let scenarios: [UpdateSimulator] = [
            .happyPath,
            .notFound,
            .error,
            .slowDownload,
            .permissionRequest,
            .cancelDuringDownload,
            .cancelDuringChecking,
            .installing,
            .autoUpdate,
        ]

        let index = sender.tag
        guard scenarios.indices.contains(index) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            scenarios[index].simulate(with: self.updateViewModel)
        }
    }

    #endif

    // MARK: - U8 (SEA-164): ⌘⇧N new-task composer shortcut

    /// Registers an `NSEvent` local monitor for ⌘⇧N.
    ///
    /// This is intentionally NOT a MainMenu.xib item — ⌘N is bound to
    /// Ghostty's `new_window` via `syncMenuShortcut` and that binding must
    /// not be shadowed. We use ⌘⇧N and a local monitor instead (D17).
    ///
    /// Scope: only fires when the task-first sidebar is the active mode
    /// (checked via the `ghostties.sidebarViewMode` defaults key). In
    /// project-first mode the event falls through unchanged.
    ///
    /// The monitor returns `nil` to swallow the event so it never reaches
    /// Ghostty's `new_window` handler (D17 requirement).
    ///
    /// **U11 collision note:** U11's AppDelegate additions are for ⌘O and
    /// Return key items in the menu. This block is entirely separate — it
    /// observes different key modifiers and touches no menu items.
    private func setupNewTaskComposerShortcut() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Guard: must be ⌘⇧N (case-insensitive).
            guard event.modifierFlags.intersection([.command, .shift, .control, .option])
                    == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "n"
            else { return event }

            // Guard: only in task-first sidebar mode (where the composer lives).
            let mode = AppDefaults.store.string(forKey: "ghostties.sidebarViewMode") ?? "projectFirst"
            guard mode == "taskFirst" else { return event }

            // Post the notification — TaskSidebarView observes it and calls
            // `composerStore.open(workspaceStore:)`.
            NotificationCenter.default.post(
                name: .openNewTaskComposer,
                object: NSApp.keyWindow
            )

            // D17: return nil to swallow — must not propagate to new_window.
            return nil
        }
    }

    /// Reclaims ⌘⇧[ / ⌘⇧] for session cycling ("Next/Previous Session" in the
    /// View menu) in every sidebar view.
    ///
    /// **Root cause of the Projects-view no-op bug this fixes:** Ghostty's
    /// default keybinds (`src/config/Config.zig` around line 7038-7047) bind
    /// these exact chords to `previous_tab`/`next_tab`. `NSWindow` asks its
    /// content view hierarchy's `performKeyEquivalent(with:)` BEFORE it asks
    /// `NSApp.mainMenu`, and `SurfaceView_AppKit.performKeyEquivalent` (see
    /// that file, `override func performKeyEquivalent`) recognizes the chord
    /// as a Ghostty binding, calls `self.keyDown(with:)` to run
    /// `previous_tab`/`next_tab` itself, and returns `true` — so our "Next/
    /// Previous Session" menu items (added in `setupWorkspaceMenuItems()`)
    /// never get a turn. `NSEvent.addLocalMonitorForEvents` runs before
    /// AppKit's key-equivalent dispatch entirely, so intercepting here and
    /// returning `nil` reliably wins the race — same pattern as
    /// `setupNewTaskComposerShortcut()` above, which solves the identical
    /// problem for ⌘⇧N vs. `new_window`.
    ///
    /// Unlike the ⌘⇧N monitor, this one is NOT gated on sidebar view mode —
    /// the whole point is that Cmd+Shift+[/] must cycle sessions identically
    /// in the Projects tab, Sessions tab, and task-first mode, so the chord
    /// is reclaimed unconditionally and dispatched through the responder
    /// chain via `NSApp.sendAction`, exactly like a menu-item click would.
    /// This is also why it can't regress on custom user keybinds: Ghostty's
    /// config never gets a chance to see this chord at all, regardless of
    /// what `previous_tab`/`next_tab` (or anything else) is bound to.
    ///
    /// Uses `characters(byApplyingModifiers: [])` rather than
    /// `charactersIgnoringModifiers` to read the base key — `[`/`]` are
    /// symbol keys, so `charactersIgnoringModifiers` still honors Shift and
    /// would report `{`/`}` for this exact chord, not `[`/`]`.
    private func setupSessionCyclingShortcut() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .control, .option])
                    == [.command, .shift]
            else { return event }

            switch event.characters(byApplyingModifiers: []) {
            case "]":
                NSApp.sendAction(#selector(TerminalController.selectNextSession(_:)), to: nil, from: nil)
                return nil

            case "[":
                NSApp.sendAction(#selector(TerminalController.selectPreviousSession(_:)), to: nil, from: nil)
                return nil

            default:
                return event
            }
        }
    }

    // MARK: - Session Keyboard Navigation (⌘T / ⌘W / ⌘1-9)

    /// Shared gate for the ⌘T/⌘W/⌘1-9 workspace-session shortcuts below:
    /// only intercept in **project-first** workspace windows — the mode with
    /// an actual session list (Projects tab or Sessions tab; see
    /// `WorkspaceSidebarView`). `contentView is WorkspaceViewContainer` is
    /// the same test the rest of the fork uses to distinguish workspace from
    /// non-workspace windows (see `TerminalController.swift`), extended with
    /// a `sidebarViewMode` check so task-first mode — which has no session
    /// list these shortcuts could act on (`TaskSidebarView` doesn't observe
    /// `.workspaceCloseSession` / `.workspaceFocusSessionAtIndex`) — falls
    /// through to upstream Ghostty ⌘T/⌘W behavior instead of going silently
    /// dead. Non-workspace windows (e.g. Quick Terminal) always fall through.
    static func isProjectFirstWorkspaceWindow(_ window: NSWindow) -> Bool {
        guard window.contentView is WorkspaceViewContainer else { return false }
        let mode = AppDefaults.store.string(forKey: "ghostties.sidebarViewMode") ?? "projectFirst"
        return mode == "projectFirst"
    }

    /// Just the `contentView is WorkspaceViewContainer` half of
    /// `isProjectFirstWorkspaceWindow(_:)` above, with no sidebar-view-mode
    /// check (F2, Phase 3 review). Used exclusively by
    /// `setupNewSessionShortcut()`: Cmd+T must reach the container in BOTH
    /// project-first and task-first workspace windows now, because
    /// `WorkspaceViewContainer`'s `.workspaceNewSession` observer (Phase 3
    /// — moved there from `WorkspaceSidebarView`) lives at the container
    /// level and doesn't care which sidebar view mode is mounted; it opens
    /// the composer overlay or creates a session instantly either way. Cmd+W
    /// and Cmd+1-9 stay on `isProjectFirstWorkspaceWindow(_:)` — they're
    /// genuinely project-first-only (task-first has no session list for
    /// them to act on).
    static func isWorkspaceWindow(_ window: NSWindow) -> Bool {
        window.contentView is WorkspaceViewContainer
    }

    /// Reclaims ⌘T for "New Session" in workspace windows (both sidebar view
    /// modes, F2 fix — see `isWorkspaceWindow(_:)`), overriding Ghostty's
    /// native `new_tab` binding — which would otherwise create a real
    /// NSWindow tab, or fall back to opening a whole new window (see
    /// `TerminalController.newTab(_:)`), neither of which matches the
    /// sidebar-session model. Same intercept-before-`performKeyEquivalent`
    /// technique as `setupSessionCyclingShortcut()` above — a local monitor
    /// runs before AppKit's key-equivalent dispatch entirely, so it reliably
    /// wins the race regardless of what's bound in `src/config/Config.zig`
    /// or the user's own keybinds.
    private func setupNewSessionShortcut() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command]
            else { return event }

            guard let window = NSApp.keyWindow, Self.isWorkspaceWindow(window) else { return event }

            // With keyboard focus in the browser, ⌘T/L/R/[/] act on it
            // (`BrowserShortcut`). Everywhere else ⌘T stays "New Session" and
            // the other keys are not ours.
            if let container = window.contentView as? WorkspaceViewContainer,
               container.handleBrowserShortcut(key: event.charactersIgnoringModifiers) {
                return nil
            }

            guard event.charactersIgnoringModifiers?.lowercased() == "t" else { return event }

            NSApp.sendAction(#selector(TerminalController.newWorkspaceSession(_:)), to: nil, from: nil)
            return nil
        }
    }

    /// ⌥⌘←/→ with the browser holding the keys: its page never lets the key
    /// reach the menu, so the swap back to the terminal is made here. A key
    /// that is not a swap (a split exists that way, no browser) passes
    /// through to upstream's `goto_split` untouched.
    private func setupFocusSwapShortcut() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .option]
            else { return event }
            let direction: BrowserFocusSwap.Direction
            switch event.keyCode {
            case 123: direction = .left
            case 124: direction = .right
            default: return event
            }
            guard let window = NSApp.keyWindow, Self.isWorkspaceWindow(window),
                  let container = window.contentView as? WorkspaceViewContainer,
                  container.focusSwap(direction)
            else { return event }
            return nil
        }
    }

    /// Reclaims ⌘W for "Close Session" in project-first workspace mode,
    /// overriding Ghostty's native `close_surface` binding (which closes the
    /// terminal surface with its own "Close Terminal?" confirmation and no
    /// notion of a sidebar session). Posts `.workspaceCloseSession`;
    /// `WorkspaceViewContainer` observes it and calls
    /// `SessionCoordinator.closeCurrentSessionWithConfirmation()`, which owns
    /// the confirm / focus-neighbor / close-window logic.
    private func setupCloseSessionShortcut() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command],
                  event.charactersIgnoringModifiers?.lowercased() == "w"
            else { return event }

            guard let window = NSApp.keyWindow, Self.isProjectFirstWorkspaceWindow(window) else { return event }

            NotificationCenter.default.post(name: .workspaceCloseSession, object: window)
            return nil
        }
    }

    /// Reclaims ⌘1-9 for positional session focus in project-first workspace
    /// mode, overriding Ghostty's native `goto_tab`/`last_tab` bindings
    /// (which act on real NSWindow tabs — irrelevant here, the sidebar IS
    /// the tab strip; see `TerminalController.relabelTabs()`). Posts
    /// `.workspaceFocusSessionAtIndex` with the pressed digit in `userInfo`;
    /// `WorkspaceViewContainer` resolves it against whichever list the
    /// mounted sidebar renders (the rail's rows when collapsed). ⌘9 always
    /// means "last visible session", not literally the 9th.
    private func setupSessionIndexShortcuts() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command],
                  let characters = event.charactersIgnoringModifiers,
                  characters.count == 1,
                  let digit = Int(characters), (1...9).contains(digit)
            else { return event }

            guard let window = NSApp.keyWindow, Self.isProjectFirstWorkspaceWindow(window) else { return event }

            NotificationCenter.default.post(
                name: .workspaceFocusSessionAtIndex,
                object: window,
                userInfo: ["index": digit]
            )
            return nil
        }
    }

    // MARK: - U11 — Task-row keyboard shortcuts (⌘O, Return)
    //
    // These items live in the View menu alongside the other workspace items.
    // ⌘⇧N is intentionally NOT wired here (D17) — it is registered via
    // NSEvent.addLocalMonitorForEvents in U8 to avoid colliding with Ghostty's
    // `new_window` binding, which syncMenuShortcuts may assign to ⌘N.
    //
    // Collision note for U8 merge: this method only touches `⌘O` and `Return`.
    // Any U8 additions to setupWorkspaceMenuItems or the local event monitor
    // are in a different code path and will not conflict.

    /// Injects `⌘O` (Open Notes) and `Return` (Activate Row) items into the
    /// View menu. Both are hidden-but-active so they fire silently without
    /// cluttering the visible menu. The actions are no-ops when no row is focused.
    private func setupTaskRowMenuItems() {
        guard let viewMenu = menuToggleFullScreen?.menu else { return }

        // "Open Task Notes" — ⌘O
        // Opens the focused row's .md file in the user's default editor.
        // Same NSWorkspace.shared.open(url) code path as the 📝 chip on hover.
        let openNotesItem = NSMenuItem(
            title: "Open Task Notes",
            action: #selector(openFocusedTaskNotes(_:)),
            keyEquivalent: "o"
        )
        openNotesItem.keyEquivalentModifierMask = [.command]
        openNotesItem.isHidden = true
        openNotesItem.allowsKeyEquivalentWhenHidden = true

        // "Activate Focused Task" — Return
        // Fires RowClickRouter.handleRowClick for the focused row.
        // The system suppresses this when a text field is first responder.
        let activateRowItem = NSMenuItem(
            title: "Activate Focused Task",
            action: #selector(activateFocusedTaskRow(_:)),
            keyEquivalent: "\r"
        )
        activateRowItem.keyEquivalentModifierMask = []
        activateRowItem.isHidden = true
        activateRowItem.allowsKeyEquivalentWhenHidden = true

        // Append after the last workspace separator (index 8 onwards is safe).
        viewMenu.addItem(openNotesItem)
        viewMenu.addItem(activateRowItem)
    }

    /// ⌘O action: open the focused row's `.md` in the user's default editor.
    /// Silent no-op when no row is focused or the file URL cannot be resolved.
    @objc private func openFocusedTaskNotes(_ sender: Any?) {
        // Menu actions arrive on the main thread; hop to MainActor for RowFocusStore.
        _Concurrency.Task { @MainActor in
            guard let task = RowFocusStore.shared.focusedTask,
                  let taskStore = RowFocusStore.shared.focusedTaskStore,
                  let url = taskStore.fileURL(for: task) else { return }
            NSWorkspace.shared.open(url)
        }
    }

    /// Return action: activate the focused row via `RowClickRouter`.
    /// Silent no-op when no row is focused.
    /// Guard: if a text field is first responder the system will consume Return
    /// before it reaches the menu, so this action is inherently text-field safe.
    @objc private func activateFocusedTaskRow(_ sender: Any?) {
        // Extra safety: skip if the first responder is a text input.
        if let firstResponder = NSApp.keyWindow?.firstResponder,
           firstResponder is NSTextField || firstResponder is NSTextView {
            return
        }
        // Menu actions arrive on the main thread; hop to MainActor for RowFocusStore.
        _Concurrency.Task { @MainActor in
        guard let task = RowFocusStore.shared.focusedTask else { return }
        // SessionCoordinator and WorkspaceStore are window-scoped; look them up
        // from the key window's TerminalController via the notification-based
        // singleton pattern used by other AppDelegate workspace actions.
        // For v0 the action falls through to the no-arg router path:
        // RowClickRouter.handleRowClick needs coordinator + workspaceStore.
        // Since AppDelegate doesn't hold per-window SwiftUI stores, we fire the
        // action via NotificationCenter so the focused TaskRowView's own
        // handleRowClick call path is used.
        //
        // Implementation: post a notification that TaskRowView observes to
        // self-activate. This keeps window scoping correct without AppDelegate
        // needing direct references to SwiftUI environment objects.
        NotificationCenter.default.post(
            name: .ghosttiesActivateFocusedTaskRow,
            object: task.id
        )
        } // end Task @MainActor
    }

    // MARK: Notifications and Events

    /// This handles events from the NSEvent.addLocalEventMonitor. We use this so we can get
    /// events without any terminal windows open.
    private func localEventHandler(_ event: NSEvent) -> NSEvent? {
        return switch event.type {
        case .keyDown:
            localEventKeyDown(event)

        default:
            event
        }
    }

    private func localEventKeyDown(_ event: NSEvent) -> NSEvent? {
        // If the tab overview is visible and escape is pressed, close it.
        // This can't POSSIBLY be right and is probably a FirstResponder problem
        // that we should handle elsewhere in our program. But this works and it
        // is guarded by the tab overview currently showing.
        if event.keyCode == 0x35, // Escape key
           let window = NSApp.keyWindow,
           let tabGroup = window.tabGroup,
           tabGroup.isOverviewVisible {
            window.toggleTabOverview(nil)
            return nil
        }

        // If we have a main window then we don't process any of the keys
        // because we let it capture and propagate.
        guard NSApp.mainWindow == nil else { return event }

        // If this event as-is would result in a key binding then we send it.
        if let app = ghostty.app, let config = ghostty.config.config {
            var ghosttyEvent = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
            let match = (event.characters ?? "").withCString { ptr in
                ghosttyEvent.text = ptr
                if !ghostty_config_key_is_binding(config, ghosttyEvent) {
                    return false
                }

                return ghostty_app_key(app, ghosttyEvent)
            }

            // If the key was handled by Ghostty we stop the event chain. If
            // the key wasn't handled then we let it fall through and continue
            // processing. This is important because some bindings may have no
            // affect at this scope.
            if match {
                return nil
            }
        }

        // If this event would be handled by our menu then we do nothing.
        if let mainMenu = NSApp.mainMenu,
           mainMenu.performKeyEquivalent(with: event) {
            return nil
        }

        // If we reach this point then we try to process the key event
        // through the Ghostty key mechanism.

        // Ghostty must be loaded
        guard let ghostty = self.ghostty.app else { return event }

        // Build our event input and call ghostty
        if ghostty_app_key(ghostty, event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)) {
            // The key was used so we want to stop it from going to our Mac app
            Ghostty.logger.debug("local key event handled event=\(event, privacy: .public)")
            return nil
        }

        return event
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        syncFloatOnTopMenu(notification.object as? NSWindow)
    }

    @objc private func quickTerminalDidChangeVisibility(_ notification: Notification) {
        guard let quickController = notification.object as? QuickTerminalController else { return }
        self.menuQuickTerminal?.state = if quickController.visible { .on } else { .off }
    }

    @objc private func ghosttyConfigDidChange(_ notification: Notification) {
        // We only care if the configuration is a global configuration, not a surface one.
        guard notification.object == nil else { return }

        // Get our managed configuration object out
        guard let config = notification.userInfo?[
            Notification.Name.GhosttyConfigChangeKey
        ] as? Ghostty.Config else { return }

        ghosttyConfigDidChange(config: config)
    }

    @MainActor @objc private func keyboardSelectionDidChange(_ notification: Notification) {
        syncMenuShortcuts(ghostty.config)
        TerminalController.all.forEach { $0.relabelTabs() }
    }

    @objc private func ghosttyBellDidRing(_ notification: Notification) {
        if ghostty.config.bellFeatures.contains(.system) {
            NSSound.beep()
        }

        if ghostty.config.bellFeatures.contains(.audio) {
            if let configPath = ghostty.config.bellAudioPath,
               let sound = NSSound(contentsOfFile: configPath.path, byReference: false) {
                sound.volume = ghostty.config.bellAudioVolume
                sound.play()
            }
        }

        if ghostty.config.bellFeatures.contains(.attention) {
            // Bounce the dock icon if we're not focused.
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    @objc private func terminalWindowHasBell(_ notification: Notification) {
        guard notification.object is BaseTerminalController else { return }
        syncDockBadge()
    }

    private func requestBadgeAuthorizationAndSet(_ center: UNUserNotificationCenter) {
        center.requestAuthorization(options: [.badge]) { granted, error in
            if let error = error {
                Self.logger.warning("Error requesting badge authorization: \(error, privacy: .public)")
                return
            }

            // Permission granted, set the badge
            if granted {
                DispatchQueue.main.async {
                    self.setDockBadge()
                }
            }
        }
    }

    private func syncDockBadge() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized:
                // If we're authorized and allow badges, then set the badge.
                if settings.badgeSetting == .enabled {
                    DispatchQueue.main.async {
                        self.setDockBadge()
                    }
                } else if settings.badgeSetting == .notSupported {
                    // If badge setting is not supported, we may be in a sandbox that doesn't allow it.
                    // We can still attempt to set the badge and hope for the best, but we should also
                    // request authorization just in case it is a permissions issue.
                    self.requestBadgeAuthorizationAndSet(center)
                }

            case .notDetermined:
                // Not determined yet, request authorization for badge
                self.requestBadgeAuthorizationAndSet(center)

            case .denied, .provisional, .ephemeral:
                // In these known non-authorized states, do not attempt to set the badge.
                break

            @unknown default:
                // Handle future unknown states by doing nothing.
                break
            }
        }
    }

    @objc private func ghosttyNewWindow(_ notification: Notification) {
        let configAny = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey]
        let config = configAny as? Ghostty.SurfaceConfiguration
        _ = TerminalController.newWindow(ghostty, withBaseConfig: config)
    }

    @objc private func ghosttyNewTab(_ notification: Notification) {
        guard let surfaceView = notification.object as? Ghostty.SurfaceView else { return }
        guard let window = surfaceView.window else { return }

        // We only want to listen to new tabs if the focused parent is
        // a regular terminal controller.
        guard window.windowController is TerminalController else { return }

        let configAny = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey]
        let config = configAny as? Ghostty.SurfaceConfiguration

        _ = TerminalController.newTab(ghostty, from: window, withBaseConfig: config)
    }

    private func setDockBadge() {
        let bellCount = NSApp.windows
            .compactMap { $0.windowController as? BaseTerminalController }
            .reduce(0) { $0 + ($1.bell ? 1 : 0) }
        let wantsBadge = ghostty.config.bellFeatures.contains(.attention) && bellCount > 0
        let label = wantsBadge ? (bellCount > 99 ? "99+" : String(bellCount)) : nil
        NSApp.dockTile.badgeLabel = label
        NSApp.dockTile.display()
    }

    private func ghosttyConfigDidChange(config: Ghostty.Config) {
        // MARK: - Ghostties fork fence (chrome follows the terminal theme)
        // The one entry point for the chrome's theme: launch, every reload,
        // and every light/dark flip (which re-resolves the config here
        // synchronously, inside `applyAppearanceToAllSurfaces`). First, so
        // nothing below that changes the app appearance can paint the
        // chrome with the previous theme. Always reached on the main thread
        // (config sync hops to main first), as `syncAppearance` assumes too.
        MainActor.assumeIsolated { ChromeThemeStore.shared.update(config: config) }
        // MARK: - End Ghostties fork fence (chrome follows the terminal theme)

        // Update the config we need to store
        self.derivedConfig = DerivedConfig(config)

        // Depending on the "window-save-state" setting we have to set the NSQuitAlwaysKeepsWindows
        // configuration. This is the only way to carefully control whether macOS invokes the
        // state restoration system.
        switch config.windowSaveState {
        case "never": UserDefaults.ghostty.setValue(false, forKey: "NSQuitAlwaysKeepsWindows")
        case "always": UserDefaults.ghostty.setValue(true, forKey: "NSQuitAlwaysKeepsWindows")
        case "default": fallthrough
        default: UserDefaults.ghostty.removeObject(forKey: "NSQuitAlwaysKeepsWindows")
        }

        // Sync our auto-update settings. If SUEnableAutomaticChecks (in our Info.plist) is
        // explicitly false (NO), auto-updates are disabled. Otherwise, we use the behavior
        // defined by our "auto-update" configuration (if set) or fall back to Sparkle
        // user-based defaults.
        if Bundle.main.infoDictionary?["SUEnableAutomaticChecks"] as? Bool == false {
            updateController.updater.automaticallyChecksForUpdates = false
            updateController.updater.automaticallyDownloadsUpdates = false
        } else if let autoUpdate = config.autoUpdate {
            updateController.updater.automaticallyChecksForUpdates =
                autoUpdate == .check || autoUpdate == .download
            updateController.updater.automaticallyDownloadsUpdates =
                autoUpdate == .download
            /*
             To test `auto-update` easily, uncomment the line below and
             delete `SUEnableAutomaticChecks` in Ghostty-Info.plist.

             Note: When `auto-update = download`, you may need to
             `Clean Build Folder` if a background install has already begun.
             */
            // updateController.updater.checkForUpdatesInBackground()
        }

        // Config could change keybindings, so update everything that depends on that
        DispatchQueue.main.async {
            self.syncMenuShortcuts(config)
        }
        TerminalController.all.forEach { $0.relabelTabs() }

        // Update our badge since config can change what we show.
        syncDockBadge()

        // Config could change window appearance. We wrap this in an async queue because when
        // this is called as part of application launch it can deadlock with an internal
        // AppKit mutex on the appearance.
        DispatchQueue.main.async { self.syncAppearance(config: config) }

        // Decide whether to hide/unhide app from dock and app switcher
        switch config.macosHidden {
        case .never:
            NSApp.setActivationPolicy(.regular)

        case .always:
            NSApp.setActivationPolicy(.accessory)
        }

        // If we have configuration errors, we need to show them.
        let c = ConfigurationErrorsController.sharedInstance
        c.errors = config.errors
        if c.errors.count > 0 {
            if c.window == nil || !c.window!.isVisible {
                c.showWindow(self)
            }
        }

        // We need to handle our global event tap depending on if there are global
        // events that we care about in Ghostty.
        if ghostty_app_has_global_keybinds(ghostty.app!) {
            if timeSinceLaunch > 5 {
                // If the process has been running for awhile we enable right away
                // because no windows are likely to pop up.
                GlobalEventTap.shared.enable()
            } else {
                // If the process just started, we wait a couple seconds to allow
                // the initial windows and so on to load so our permissions dialog
                // doesn't get buried.
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) {
                    GlobalEventTap.shared.enable()
                }
            }
        } else {
            GlobalEventTap.shared.disable()
        }

        updateAppIcon(from: config)
    }

    /// Temporarily override the configured application appearance for this session.
    /// A nil appearance restores the configured appearance.
    func setAppearance(_ appearance: Appearance?) {
        appearanceOverride = appearance
        syncAppearance(config: ghostty.config)

        NSApplication.shared.windows
            .compactMap { $0.windowController as? BaseTerminalController }
            .forEach { $0.syncAppearance() }
    }

    /// Sync the appearance of our app with the theme specified in the config.
    private func syncAppearance(config: Ghostty.Config) {
        // MARK: - Ghostties fork fence (appearance mode, DEBUG appearance preview)
        // A session override (`set_window_theme`) wins, then the config's
        // light/dark window-theme, then Settings > Appearance > Mode;
        // otherwise Ghostty's own handling (`ghostty`, `auto`) stands.
        let mode = GhosttiesAppearanceMode.stored(in: GhosttiesThemePicks.appDefaults)
        let configured: NSAppearance? = if let appearanceOverride {
            appearanceOverride.nsAppearance
        } else {
            GhosttiesAppearanceMode.resolvedAppearanceName(
                configWindowTheme: config.windowTheme, mode: mode
            ).flatMap { NSAppearance(named: $0) } ?? NSAppearance(ghosttyConfig: config)
        }
        #if DEBUG
        // The inspector's forced light/dark outranks the above; the preview
        // records it to hand back on `auto`.
        // Always reached on the main thread (config sync hops to main first).
        MainActor.assumeIsolated { SidebarAppearancePreview.applyAppAppearance(configured: configured) }
        #else
        NSApplication.shared.appearance = configured
        #endif
        // MARK: - End Ghostties fork fence (appearance mode, DEBUG appearance preview)
    }

    /// Re-applies the appearance after Settings changed the mode. Setting
    /// `NSApp.appearance` fires the `effectiveAppearance` observer, which
    /// pushes the new scheme to libghostty and every surface.
    func applyAppearanceMode() {
        syncAppearance(config: ghostty.config)
    }

    private func updateAppIcon(from config: Ghostty.Config) {
        _Concurrency.Task.detached {
            await self.appIconUpdater.update(icon: AppIcon(config: config))
        }
    }

    // MARK: - Restorable State

    /// We support NSSecureCoding for restorable state. Required as of macOS Sonoma (14) but a good idea anyways.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }

    func application(_ app: NSApplication, willEncodeRestorableState coder: NSCoder) {
        guard ghostty.config.windowSaveState != "never" else { return }

        // Encode our quick terminal state if we have it.
        switch quickTerminalControllerState {
        case .initialized(let controller) where controller.restorable:
            let data = QuickTerminalRestorableState(from: controller)
            data.encode(with: coder)

        case .pendingRestore(let state):
            state.encode(with: coder)

        default:
            break
        }
    }

    func application(_ app: NSApplication, didDecodeRestorableState coder: NSCoder) {
        Self.logger.debug("application will restore window state")

        // Decode our quick terminal state.
        if ghostty.config.windowSaveState != "never",
            let state = QuickTerminalRestorableState(coder: coder) {
            quickTerminalControllerState = .pendingRestore(state)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive: UNNotificationResponse,
        withCompletionHandler: () -> Void
    ) {
        ghostty.handleUserNotification(response: didReceive)
        withCompletionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent: UNNotification,
        withCompletionHandler: (UNNotificationPresentationOptions) -> Void
    ) {
        let shouldPresent = ghostty.shouldPresentNotification(notification: willPresent)
        let options: UNNotificationPresentationOptions = shouldPresent ? [.banner, .sound] : []
        withCompletionHandler(options)
    }

    // MARK: - GhosttyAppDelegate

    func findSurface(forUUID uuid: UUID) -> Ghostty.SurfaceView? {
        for c in TerminalController.all {
            for view in c.surfaceTree where view.id == uuid {
                return view
            }
        }

        return nil
    }

    // MARK: - Global State

    func setSecureInput(_ mode: Ghostty.SetSecureInput) {
        let input = SecureInput.shared
        switch mode {
        case .on:
            input.global = true

        case .off:
            input.global = false

        case .toggle:
            input.global.toggle()
        }
        self.menuSecureInput?.state = if input.global { .on } else { .off }
        UserDefaults.ghostty.set(input.global, forKey: "SecureInput")
    }

    // MARK: - IB Actions

    /// App menu "Settings…" (Cmd+,): the Settings window, on the pane shown
    /// last. The `open_config` keybind lands here too (`Ghostty.App`).
    @IBAction func openSettings(_ sender: Any?) {
        GhosttiesSettingsWindowController.shared.show()
    }

    /// App menu "MCP Sources…": the Settings window's MCP Sources pane.
    @IBAction func showMCPSources(_ sender: Any?) {
        GhosttiesSettingsWindowController.shared.show(pane: .mcpSources)
    }

    @IBAction func reloadConfig(_ sender: Any?) {
        ghostty.reloadConfig()
    }

    // MARK: - Ghostties fork fence (color scheme reaches every surface)
    /// View > Refresh Appearance: re-push the system light/dark scheme to every
    /// surface, ignoring each controller's cached "already applied" scheme.
    @IBAction func refreshAppearance(_ sender: Any?) {
        applyAppearanceToAllSurfaces(force: true)
    }

    /// Every terminal controller that can own surfaces: all windows (visible
    /// or not) plus the quick terminal if it has been created.
    var allSurfaceControllers: [BaseTerminalController] {
        var controllers: [BaseTerminalController] = TerminalController.all
        if case .initialized(let quick) = quickTerminalControllerState {
            controllers.append(quick)
        }
        return controllers
    }

    /// Single entry point for "the system appearance changed" (the
    /// `effectiveAppearance` observer) and View > Refresh Appearance.
    /// The app-level call only re-themes the config and future surfaces, and
    /// upstream pushes the scheme to a surface only when its window syncs, so
    /// this also reaches every controller's tree directly and broadcasts for
    /// the sidebar's off-window sessions. `force` bypasses each controller's
    /// applied-scheme guard.
    func applyAppearanceToAllSurfaces(force: Bool) {
        guard let app = ghostty.app else { return }
        let scheme = NSApplication.shared.effectiveAppearance.ghosttyColorScheme
        ghostty_app_set_color_scheme(app, scheme)
        NotificationCenter.default.post(
            name: .ghosttyColorSchemeDidChange,
            object: ghostty,
            userInfo: [Notification.Name.GhosttyColorSchemeKey: scheme]
        )
        for controller in allSurfaceControllers {
            controller.updateColorSchemeForSurfaceTree(force: force)
        }
    }
    // MARK: - End Ghostties fork fence (color scheme reaches every surface)

    @IBAction func checkForUpdates(_ sender: Any?) {
        updateController.checkForUpdates()
        // UpdateSimulator.happyPath.simulate(with: updateViewModel)
    }

    @IBAction func newWindow(_ sender: Any?) {
        _ = TerminalController.newWindow(ghostty)
    }

    @IBAction func newTab(_ sender: Any?) {
        _ = TerminalController.newTab(
            ghostty,
            from: TerminalController.preferredParent?.window
        )
    }

    @IBAction func closeAllWindows(_ sender: Any?) {
        TerminalController.closeAllWindows()
        AboutController.shared.hide()
    }

    @IBAction func showAbout(_ sender: Any?) {
        AboutController.shared.show()
    }

    @IBAction func showHelp(_ sender: Any) {
        guard let url = URL(string: "https://ghostty.org/docs") else { return }
        NSWorkspace.shared.open(url)
    }

    @IBAction func toggleSecureInput(_ sender: Any) {
        setSecureInput(.toggle)
    }

    @IBAction func toggleQuickTerminal(_ sender: Any) {
        quickController.toggle()
    }

    /// Toggles visibility of all Ghosty Terminal windows. When hidden, activates Ghostty as the frontmost application
    @IBAction func toggleVisibility(_ sender: Any) {
        // If we have focus, then we hide all windows.
        if NSApp.isActive {
            // Toggle visibility doesn't do anything if the focused window is native
            // fullscreen. This is only relevant if Ghostty is active.
            guard let keyWindow = NSApp.keyWindow,
                  !keyWindow.styleMask.contains(.fullScreen) else { return }

            NSApp.hide(nil)
            return
        }

        // If we're not active, we want to become active
        NSApp.activate(ignoringOtherApps: true)

        // Bring all windows to the front. Note: we don't use NSApp.unhide because
        // that will unhide ALL hidden windows. We want to only bring forward the
        // ones that we hid.
        hiddenState?.restore()
        hiddenState = nil
    }

    @IBAction func bringAllToFront(_ sender: Any) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        NSApplication.shared.arrangeInFront(sender)
    }

    @IBAction func undo(_ sender: Any?) {
        undoManager.undo()
    }

    @IBAction func redo(_ sender: Any?) {
        undoManager.redo()
    }

    private struct DerivedConfig {
        let initialWindow: Bool
        let shouldQuitAfterLastWindowClosed: Bool
        let quickTerminalPosition: QuickTerminalPosition

        init() {
            self.initialWindow = true
            self.shouldQuitAfterLastWindowClosed = false
            self.quickTerminalPosition = .top
        }

        init(_ config: Ghostty.Config) {
            self.initialWindow = config.initialWindow
            self.shouldQuitAfterLastWindowClosed = config.shouldQuitAfterLastWindowClosed
            self.quickTerminalPosition = config.quickTerminalPosition
        }
    }

    struct ToggleVisibilityState {
        let hiddenWindows: [Weak<NSWindow>]
        let keyWindow: Weak<NSWindow>?

        fileprivate init() {
            // We need to know the key window so that we can bring focus back to the
            // right window if it was hidden.
            self.keyWindow = if let keyWindow = NSApp.keyWindow {
                .init(keyWindow)
            } else {
                nil
            }

            // We need to keep track of the windows that were visible because we only
            // want to bring back these windows if we remove the toggle.
            //
            // We also ignore fullscreen windows because they don't hide anyways.
            var visibleWindows = [Weak<NSWindow>]()
            NSApp.windows.filter {
                $0.isVisible &&
                !$0.styleMask.contains(.fullScreen)
            }.forEach { window in
                // We only keep track of selectedWindow if it's in a tabGroup,
                // so we can keep its selection state when restoring
                let windowToHide = window.tabGroup?.selectedWindow ?? window
                if !visibleWindows.contains(where: { $0.value === windowToHide }) {
                    visibleWindows.append(Weak(windowToHide))
                }
            }
            self.hiddenWindows = visibleWindows
        }

        func restore() {
            hiddenWindows.forEach { $0.value?.orderFrontRegardless() }
            keyWindow?.value?.makeKey()
        }
    }
}

// MARK: Menu

extension AppDelegate {
    /// This is called for the dock right-click menu.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        return dockMenu
    }

    private func reloadDockMenu() {
        let newWindow = NSMenuItem(title: "New Window", action: #selector(newWindow), keyEquivalent: "")
        let newTab = NSMenuItem(title: "New Tab", action: #selector(newTab), keyEquivalent: "")

        dockMenu.removeAllItems()
        dockMenu.addItem(newWindow)
        dockMenu.addItem(newTab)
    }

    /// Setup all the images for our menu items.
    private func setupMenuImages() {
        // Note: This COULD Be done all in the xib file, but I find it easier to
        // modify this stuff as code.
        self.menuAbout?.setImageIfDesired(systemSymbolName: "info.circle")
        self.menuCheckForUpdates?.setImageIfDesired(systemSymbolName: "square.and.arrow.down")
        self.menuOpenConfig?.setImageIfDesired(systemSymbolName: "gear")
        self.menuReloadConfig?.setImageIfDesired(systemSymbolName: "arrow.trianglehead.2.clockwise.rotate.90")
        self.menuSecureInput?.setImageIfDesired(systemSymbolName: "lock.display")
        self.menuNewWindow?.setImageIfDesired(systemSymbolName: "macwindow.badge.plus")
        self.menuNewTab?.setImageIfDesired(systemSymbolName: "macwindow")
        self.menuSplitRight?.setImageIfDesired(systemSymbolName: "rectangle.righthalf.inset.filled")
        self.menuSplitLeft?.setImageIfDesired(systemSymbolName: "rectangle.leadinghalf.inset.filled")
        self.menuSplitUp?.setImageIfDesired(systemSymbolName: "rectangle.tophalf.inset.filled")
        self.menuSplitDown?.setImageIfDesired(systemSymbolName: "rectangle.bottomhalf.inset.filled")
        self.menuClose?.setImageIfDesired(systemSymbolName: "xmark")
        self.menuPasteSelection?.setImageIfDesired(systemSymbolName: "doc.on.clipboard.fill")
        self.menuIncreaseFontSize?.setImageIfDesired(systemSymbolName: "textformat.size.larger")
        self.menuResetFontSize?.setImageIfDesired(systemSymbolName: "textformat.size")
        self.menuDecreaseFontSize?.setImageIfDesired(systemSymbolName: "textformat.size.smaller")
        self.menuCommandPalette?.setImageIfDesired(systemSymbolName: "filemenu.and.selection")
        self.menuQuickTerminal?.setImageIfDesired(systemSymbolName: "apple.terminal")
        self.menuChangeTabTitle?.setImageIfDesired(systemSymbolName: "pencil.line")
        self.menuTerminalInspector?.setImageIfDesired(systemSymbolName: "scope")
        self.menuReadonly?.setImageIfDesired(systemSymbolName: "eye.fill")
        self.menuSetAsDefaultTerminal?.setImageIfDesired(systemSymbolName: "star.fill")
        self.menuToggleFullScreen?.setImageIfDesired(systemSymbolName: "square.arrowtriangle.4.outward")
        self.menuToggleVisibility?.setImageIfDesired(systemSymbolName: "eye")
        self.menuZoomSplit?.setImageIfDesired(systemSymbolName: "arrow.up.left.and.arrow.down.right")
        self.menuPreviousSplit?.setImageIfDesired(systemSymbolName: "chevron.backward.2")
        self.menuNextSplit?.setImageIfDesired(systemSymbolName: "chevron.forward.2")
        self.menuEqualizeSplits?.setImageIfDesired(systemSymbolName: "inset.filled.topleft.topright.bottomleft.bottomright.rectangle")
        self.menuSelectSplitLeft?.setImageIfDesired(systemSymbolName: "arrow.left")
        self.menuSelectSplitRight?.setImageIfDesired(systemSymbolName: "arrow.right")
        self.menuSelectSplitAbove?.setImageIfDesired(systemSymbolName: "arrow.up")
        self.menuSelectSplitBelow?.setImageIfDesired(systemSymbolName: "arrow.down")
        self.menuMoveSplitDividerUp?.setImageIfDesired(systemSymbolName: "arrow.up.to.line")
        self.menuMoveSplitDividerDown?.setImageIfDesired(systemSymbolName: "arrow.down.to.line")
        self.menuMoveSplitDividerLeft?.setImageIfDesired(systemSymbolName: "arrow.left.to.line")
        self.menuMoveSplitDividerRight?.setImageIfDesired(systemSymbolName: "arrow.right.to.line")
        self.menuFloatOnTop?.setImageIfDesired(systemSymbolName: "square.filled.on.square")
        self.menuFindParent?.setImageIfDesired(systemSymbolName: "text.page.badge.magnifyingglass")
    }

    /// Sync all of our menu item keyboard shortcuts with the Ghostty configuration.
    @MainActor func syncMenuShortcuts(_ config: Ghostty.Config) {
        guard ghostty.readiness == .ready else { return }

        menuShortcutManager.reset()

        syncMenuShortcut(config, action: "check_for_updates", menuItem: self.menuCheckForUpdates)
        syncMenuShortcut(config, action: "open_config", menuItem: self.menuOpenConfig)
        syncMenuShortcut(config, action: "reload_config", menuItem: self.menuReloadConfig)
        syncMenuShortcut(config, action: "quit", menuItem: self.menuQuit)

        syncMenuShortcut(config, action: "new_window", menuItem: self.menuNewWindow)
        syncMenuShortcut(config, action: "new_tab", menuItem: self.menuNewTab)
        syncMenuShortcut(config, action: "close_surface", menuItem: self.menuClose)
        syncMenuShortcut(config, action: "close_tab", menuItem: self.menuCloseTab)
        syncMenuShortcut(config, action: "close_window", menuItem: self.menuCloseWindow)
        syncMenuShortcut(config, action: "close_all_windows", menuItem: self.menuCloseAllWindows)
        syncMenuShortcut(config, action: "new_split:right", menuItem: self.menuSplitRight)
        syncMenuShortcut(config, action: "new_split:left", menuItem: self.menuSplitLeft)
        syncMenuShortcut(config, action: "new_split:down", menuItem: self.menuSplitDown)
        syncMenuShortcut(config, action: "new_split:up", menuItem: self.menuSplitUp)

        syncMenuShortcut(config, action: "undo", menuItem: self.menuUndo)
        syncMenuShortcut(config, action: "redo", menuItem: self.menuRedo)
        syncMenuShortcut(config, action: "copy_to_clipboard", menuItem: self.menuCopy)
        syncMenuShortcut(config, action: "paste_from_clipboard", menuItem: self.menuPaste)
        syncMenuShortcut(config, action: "paste_from_selection", menuItem: self.menuPasteSelection)
        syncMenuShortcut(config, action: "select_all", menuItem: self.menuSelectAll)
        // Ghostties: synced so a terminal binding still runs its menu item, but
        // the menu's own keys stay the Mac's.
        setEditMenuKeys()
        syncMenuShortcut(config, action: "start_search", menuItem: self.menuFind)
        syncMenuShortcut(config, action: "end_search", menuItem: self.menuHideFindBar)
        syncMenuShortcut(config, action: "search_selection", menuItem: self.menuSelectionForFind)
        syncMenuShortcut(config, action: "scroll_to_selection", menuItem: self.menuScrollToSelection)
        syncMenuShortcut(config, action: "navigate_search:next", menuItem: self.menuFindNext)
        syncMenuShortcut(config, action: "navigate_search:previous", menuItem: self.menuFindPrevious)

        syncMenuShortcut(config, action: "toggle_split_zoom", menuItem: self.menuZoomSplit)
        syncMenuShortcut(config, action: "goto_split:previous", menuItem: self.menuPreviousSplit)
        syncMenuShortcut(config, action: "goto_split:next", menuItem: self.menuNextSplit)
        syncMenuShortcut(config, action: "goto_split:up", menuItem: self.menuSelectSplitAbove)
        syncMenuShortcut(config, action: "goto_split:down", menuItem: self.menuSelectSplitBelow)
        syncMenuShortcut(config, action: "goto_split:left", menuItem: self.menuSelectSplitLeft)
        syncMenuShortcut(config, action: "goto_split:right", menuItem: self.menuSelectSplitRight)
        syncMenuShortcut(config, action: "resize_split:up,10", menuItem: self.menuMoveSplitDividerUp)
        syncMenuShortcut(config, action: "resize_split:down,10", menuItem: self.menuMoveSplitDividerDown)
        syncMenuShortcut(config, action: "resize_split:right,10", menuItem: self.menuMoveSplitDividerRight)
        syncMenuShortcut(config, action: "resize_split:left,10", menuItem: self.menuMoveSplitDividerLeft)
        syncMenuShortcut(config, action: "equalize_splits", menuItem: self.menuEqualizeSplits)
        syncMenuShortcut(config, action: "reset_window_size", menuItem: self.menuReturnToDefaultSize)

        syncMenuShortcut(config, action: "increase_font_size:1", menuItem: self.menuIncreaseFontSize)
        syncMenuShortcut(config, action: "decrease_font_size:1", menuItem: self.menuDecreaseFontSize)
        syncMenuShortcut(config, action: "reset_font_size", menuItem: self.menuResetFontSize)
        syncMenuShortcut(config, action: "prompt_surface_title", menuItem: self.menuChangeTitle)
        syncMenuShortcut(config, action: "prompt_tab_title", menuItem: self.menuChangeTabTitle)
        syncMenuShortcut(config, action: "toggle_quick_terminal", menuItem: self.menuQuickTerminal)
        syncMenuShortcut(config, action: "toggle_visibility", menuItem: self.menuToggleVisibility)
        syncMenuShortcut(config, action: "toggle_window_float_on_top", menuItem: self.menuFloatOnTop)
        syncMenuShortcut(config, action: "inspector:toggle", menuItem: self.menuTerminalInspector)
        syncMenuShortcut(config, action: "toggle_command_palette", menuItem: self.menuCommandPalette)

        syncMenuShortcut(config, action: "toggle_secure_input", menuItem: self.menuSecureInput)

        // This menu item is NOT synced with the configuration because it disables macOS
        // global fullscreen keyboard shortcut. The shortcut in the Ghostty config will continue
        // to work but it won't be reflected in the menu item.
        //
        // syncMenuShortcut(config, action: "toggle_fullscreen", menuItem: self.menuToggleFullScreen)

        // Dock menu
        reloadDockMenu()
    }

    @MainActor private func syncMenuShortcut(_ config: Ghostty.Config, action: String, menuItem: NSMenuItem?) {
        menuShortcutManager.syncMenuShortcut(config, action: action, menuItem: menuItem)
    }

    @MainActor func performGhosttyBindingMenuKeyEquivalent(with event: NSEvent) -> Bool {
        menuShortcutManager.performGhosttyBindingMenuKeyEquivalent(with: event)
    }
}

// MARK: Floating Windows

extension AppDelegate {
    func syncFloatOnTopMenu(_ window: NSWindow?) {
        guard let window = (window ?? NSApp.keyWindow) as? TerminalWindow else {
            // If some other window became key we always turn this off
            self.menuFloatOnTop?.state = .off
            return
        }

        self.menuFloatOnTop?.state = window.level == .floating ? .on : .off
    }

    @IBAction func floatOnTop(_ menuItem: NSMenuItem) {
        menuItem.state = menuItem.state == .on ? .off : .on
        guard let window = NSApp.keyWindow else { return }
        window.level = menuItem.state == .on ? .floating : .normal
    }

    @IBAction func useAsDefault(_ sender: NSMenuItem) {
        let ud = UserDefaults.ghostty
        let key = TerminalWindow.defaultLevelKey
        if menuFloatOnTop?.state == .on {
            ud.set(NSWindow.Level.floating, forKey: key)
        } else {
            ud.removeObject(forKey: key)
        }
    }

    @IBAction func setAsDefaultTerminal(_ sender: NSMenuItem) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .unixExecutable) { error in
            guard let error else { return }
            _Concurrency.Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "Failed to Set Default Terminal"
                alert.informativeText = """
                Ghostties could not be set as the default terminal application.

                Error: \(error.localizedDescription)
                """
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }
}

// MARK: NSMenuItemValidation

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setAsDefaultTerminal(_:)):
            return NSWorkspace.shared.defaultTerminal != Bundle.main.bundleURL

        case #selector(floatOnTop(_:)),
            #selector(useAsDefault(_:)):
            // Float on top items only active if the key window is a primary
            // terminal window (not quick terminal).
            return NSApp.keyWindow is TerminalWindow

        case #selector(undo(_:)):
            if undoManager.canUndo {
                item.title = "Undo \(undoManager.undoActionName)"
            } else {
                item.title = "Undo"
            }
            return undoManager.canUndo

        case #selector(redo(_:)):
            if undoManager.canRedo {
                item.title = "Redo \(undoManager.redoActionName)"
            } else {
                item.title = "Redo"
            }
            return undoManager.canRedo

        #if DEBUG
        case #selector(toggleBuildInfoBadge(_:)):
            item.state = AppDefaults.store.bool(forKey: buildInfoBadgeStorageKey) ? .on : .off
            return true
        #endif

        default:
            return true
        }
    }
}

// MARK: MXMetricManagerSubscriber

extension AppDelegate {
    func didReceive(_ payloads: [MXMetricPayload]) {
        let dir = metricsDirectory()
        guard let dir else { return }
        for payload in payloads {
            let data = payload.jsonRepresentation()
            let name = "metrics-\(ISO8601DateFormatter().string(from: payload.timeStampEnd)).json"
            let url = dir.appendingPathComponent(name)
            try? data.write(to: url, options: .atomic)
        }
        pruneOldMetrics(in: dir, keepLast: 7)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let dir = metricsDirectory()
        guard let dir else { return }
        for payload in payloads {
            let data = payload.jsonRepresentation()
            let name = "diag-\(ISO8601DateFormatter().string(from: payload.timeStampEnd)).json"
            let url = dir.appendingPathComponent(name)
            try? data.write(to: url, options: .atomic)
        }
        pruneOldMetrics(in: dir, keepLast: 7)
    }

    private func metricsDirectory() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("Ghostties/metrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func pruneOldMetrics(in dir: URL, keepLast: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
        ) else { return }
        let sorted = files.sorted {
            let d0 = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let d1 = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return d0 > d1
        }
        for url in sorted.dropFirst(keepLast) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - Termination Flow

extension AppDelegate {
    func terminate() -> NSApplication.TerminateReply {
        let controllersNeedConfirmation = NSApplication.shared.windows
            .compactMap { $0.windowController as? BaseTerminalController }
            .filter { !$0.windowCanBeClosedWithoutConfirmation() }

        guard !controllersNeedConfirmation.isEmpty else {
            return .terminateNow
        }

        if controllersNeedConfirmation.count == 1 {
            _Concurrency.Task {
                let response = await controllersNeedConfirmation[0].confirmCloseAsync(
                    messageText: "Quit Ghostties?",
                    informativeText: "The terminal still has a running process. If you quit, the process will be killed.",
                    confirmButtonTitle: "Terminate",
                )

                if [.OK, .alertFirstButtonReturn].contains(response) {
                    await NSApp.reply(toApplicationShouldTerminate: true)
                } else {
                    await NSApp.reply(toApplicationShouldTerminate: false)
                }
            }

            return .terminateLater
        } else {
            let alert = NSAlert.reviewWindowsAlert(
                messageText: "You have \(controllersNeedConfirmation.count) windows with running processes. Do you want to review these windows before quitting?"
            )

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                reviewWindows(controllersNeedConfirmation)
                return .terminateLater
            case .alertSecondButtonReturn:
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }

    private func reviewWindows(_ controllers: [BaseTerminalController]) {
        _Concurrency.Task {
            for controller in controllers {
                let response = await controller.confirmCloseAsync(
                    messageText: "Quit Ghostties?",
                    informativeText: "The terminal still has a running process. If you quit, the process will be killed.",
                    confirmButtonTitle: "Terminate",
                )

                if [.OK, .alertFirstButtonReturn].contains(response) {
                    // Close this window and until next review is cancelled
                    await controller.window?.close()
                    continue
                } else {
                    await NSApp.reply(toApplicationShouldTerminate: false)
                    // Cancel the review
                    return
                }
            }
            await NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}

/// Represents the state of the quick terminal controller.
private enum QuickTerminalState {
    /// Controller has not been initialized and has no pending restoration state.
    case uninitialized
    /// Restoration state is pending; controller will use this when first accessed.
    case pendingRestore(QuickTerminalRestorableState)
    /// Controller has been initialized.
    case initialized(QuickTerminalController)
}
