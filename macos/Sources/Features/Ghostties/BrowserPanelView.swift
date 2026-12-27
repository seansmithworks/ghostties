import AppKit

/// Container for the browser panel content: navigation bar + tab bar + browser view area.
/// This view sits inside `browserShadowHost` (which provides shadow and rounded corners).
@MainActor
final class BrowserPanelView: NSView {
    let navigationBar = BrowserNavigationBar()
    let tabBar = BrowserTabBar()

    /// Placeholder for the browser content area (CEFBrowserView goes here in Step 9).
    let contentArea: NSView = {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        return view
    }()

    /// Inline empty state shown over `contentArea` when the browser could
    /// not start (watchdog timeout, or CEF unavailable). Hidden by default.
    let failureStateView = BrowserFailureStateView()

    #if DEBUG
    /// Ring in the driving terminal's ghost colour while an agent is attached.
    private let drivenByRing = BrowserDrivenByRing()
    #endif

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = WorkspaceLayout.terminalCornerRadius
        layer?.cornerCurve = .continuous

        addSubview(navigationBar)
        addSubview(tabBar)
        addSubview(contentArea)
        addSubview(failureStateView)
        #if DEBUG
        // Last, so it draws over the page.
        addSubview(drivenByRing)
        drivenByRing.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            drivenByRing.topAnchor.constraint(equalTo: topAnchor),
            drivenByRing.leadingAnchor.constraint(equalTo: leadingAnchor),
            drivenByRing.trailingAnchor.constraint(equalTo: trailingAnchor),
            drivenByRing.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        #endif

        navigationBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            // Navigation bar (top, fixed height)
            navigationBar.topAnchor.constraint(equalTo: topAnchor),
            navigationBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            navigationBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            navigationBar.heightAnchor.constraint(
                equalToConstant: WorkspaceLayout.terminalTitleBarHeight),

            // Tab bar (below nav, its own fixed height, shown at every tab count)
            tabBar.topAnchor.constraint(equalTo: navigationBar.bottomAnchor),
            tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),

            // Content area (fills between tab bar and bottom)
            contentArea.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            contentArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentArea.bottomAnchor.constraint(equalTo: bottomAnchor),

            // Failure state overlays the content area exactly.
            failureStateView.topAnchor.constraint(equalTo: contentArea.topAnchor),
            failureStateView.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            failureStateView.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            failureStateView.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor),
        ])
    }

    #if DEBUG
    /// "Driven by <name>": the ring and the navigation bar's pill, both in
    /// `color`. Nil hides both.
    func setDrivenBy(name: String?, color: NSColor?) {
        drivenByRing.color = color
        drivenByRing.isHidden = name == nil
        navigationBar.setDrivenBy(name: name, color: color)
    }
    #endif
}
