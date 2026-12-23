import AppKit
import SwiftUI

/// URL bar + navigation controls for the browser panel.
/// Layout: [<] [>] [↻] [____URL field____] [Point] [Expand] [DevTools]
@MainActor
final class BrowserNavigationBar: NSView {
    let backButton: NSButton
    let forwardButton: NSButton
    let reloadButton: NSButton
    let urlField: NSTextField
    /// Points at things on the page for the agent; lit while it does.
    let pointButton: NSButton
    /// Fills the canvas with a thread's browser, or puts it back beside the
    /// terminal; hidden for a browser that has no terminal to sit beside.
    let fullCanvasButton: NSButton
    let devToolsButton: NSButton
    /// The buttons after the URL field. A stack, so a hidden one leaves no gap.
    private let trailingButtons: NSStackView
    #if DEBUG
    /// "Driven by <session>" while an agent is attached; hidden otherwise.
    let drivenByPill = BrowserDrivenByPill()
    private var urlFieldTrailingToDevTools: NSLayoutConstraint!
    private var urlFieldTrailingToPill: NSLayoutConstraint!
    #endif

    override init(frame: NSRect) {
        backButton = Self.makeSymbolButton(
            symbolName: "chevron.left",
            accessibilityDescription: "Back"
        )
        forwardButton = Self.makeSymbolButton(
            symbolName: "chevron.right",
            accessibilityDescription: "Forward"
        )
        reloadButton = Self.makeSymbolButton(
            symbolName: "arrow.clockwise",
            accessibilityDescription: "Reload"
        )
        pointButton = Self.makeSymbolButton(symbolName: "scope", accessibilityDescription: "Point at the Page")
        pointButton.toolTip = "Point at the Page"
        pointButton.setButtonType(.pushOnPushOff)
        pointButton.wantsLayer = true
        pointButton.layer?.cornerRadius = Radius.r6
        fullCanvasButton = Self.makeSymbolButton(
            symbolName: Self.fullCanvasSymbol(isFull: false),
            accessibilityDescription: Self.fullCanvasLabel(isFull: false)
        )
        fullCanvasButton.toolTip = Self.fullCanvasLabel(isFull: false)
        fullCanvasButton.isHidden = true
        devToolsButton = Self.makeSymbolButton(
            symbolName: "wrench.and.screwdriver",
            accessibilityDescription: "Developer Tools"
        )
        trailingButtons = NSStackView(views: [pointButton, fullCanvasButton, devToolsButton])
        trailingButtons.spacing = Space.s4
        trailingButtons.translatesAutoresizingMaskIntoConstraints = false

        urlField = NSTextField()
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.font = TypeRole.label.nsFont()
        urlField.placeholderString = "Enter URL…"
        urlField.bezelStyle = .roundedBezel
        urlField.lineBreakMode = .byTruncatingTail
        urlField.cell?.truncatesLastVisibleLine = true
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setup() {
        let buttons = [backButton, forwardButton, reloadButton]
        for button in buttons {
            addSubview(button)
        }
        addSubview(urlField)
        addSubview(trailingButtons)
        let urlFieldTrailing = urlField.trailingAnchor.constraint(equalTo: trailingButtons.leadingAnchor, constant: -8)
        #if DEBUG
        addSubview(drivenByPill)
        urlFieldTrailingToDevTools = urlFieldTrailing
        urlFieldTrailingToPill = urlField.trailingAnchor.constraint(equalTo: drivenByPill.leadingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            drivenByPill.trailingAnchor.constraint(equalTo: trailingButtons.leadingAnchor, constant: -8),
            drivenByPill.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        #endif

        // Disable forward/back by default (no history yet).
        backButton.isEnabled = false
        forwardButton.isEnabled = false

        NSLayoutConstraint.activate([
            // Back button
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            // Forward button
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
            forwardButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            // Reload button
            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 4),
            reloadButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            // URL field — flexible width
            urlField.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 8),
            urlFieldTrailing,
            urlField.centerYAnchor.constraint(equalTo: centerYAnchor),

            pointButton.widthAnchor.constraint(equalToConstant: 22),
            pointButton.heightAnchor.constraint(equalToConstant: 20),

            // Point, expand and DevTools at trailing edge
            trailingButtons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            trailingButtons.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// Shows the active tab's loading and history state: the back and forward
    /// buttons, and the reload button as Stop while loading.
    func reflect(isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        reloadButton.image = NSImage(
            systemSymbolName: isLoading ? "xmark" : "arrow.clockwise",
            accessibilityDescription: isLoading ? "Stop" : "Reload"
        )
    }

    func setPointing(_ isOn: Bool) {
        pointButton.state = isOn ? .on : .off
        pointButton.contentTintColor = isOn ? .white : .secondaryLabelColor
        pointButton.layer?.backgroundColor = isOn ? NSColor(WorkspaceLayout.composerSelectionAccent).cgColor : nil
    }

    /// Shows the expand button as what pressing it does next, or hides it
    /// (nil).
    func setFullCanvas(_ isFull: Bool?) {
        fullCanvasButton.isHidden = isFull == nil
        guard let isFull else { return }
        let label = Self.fullCanvasLabel(isFull: isFull)
        fullCanvasButton.image = NSImage(
            systemSymbolName: Self.fullCanvasSymbol(isFull: isFull),
            accessibilityDescription: label
        )
        fullCanvasButton.toolTip = label
    }

    private static func fullCanvasSymbol(isFull: Bool) -> String {
        isFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }

    private static func fullCanvasLabel(isFull: Bool) -> String {
        isFull ? "Show Beside Terminal" : "Fill Canvas"
    }

    /// Puts the cursor in the URL field with its whole text selected.
    func focusURLField() {
        window?.makeFirstResponder(urlField)
        urlField.currentEditor()?.selectAll(nil)
    }

    #if DEBUG
    /// Shows the pill naming the driving session, or hides it (nil).
    func setDrivenBy(name: String?, color: NSColor?) {
        let shown = name != nil
        if let name { drivenByPill.name = name }
        drivenByPill.color = color
        drivenByPill.isHidden = !shown
        // Off before on, so the two never hold the field at once.
        let (on, off) = shown ? (urlFieldTrailingToPill!, urlFieldTrailingToDevTools!) : (urlFieldTrailingToDevTools!, urlFieldTrailingToPill!)
        off.isActive = false
        on.isActive = true
    }
    #endif

    // MARK: - Factory

    private static func makeSymbolButton(
        symbolName: String,
        accessibilityDescription: String
    ) -> NSButton {
        let button = NSButton()
        button.image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: accessibilityDescription
        )
        button.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 13, weight: .medium
        )
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .vertical)
        return button
    }
}
