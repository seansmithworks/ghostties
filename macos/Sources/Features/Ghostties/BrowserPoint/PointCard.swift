import AppKit
import GhosttiesCore
import SwiftUI

/// The card over the page while pointing: what is picked, its dials, a note
/// for the agent, a clip of what happens there, and Send. It is the app's own
/// and not the page's, so a page can't type in it, press its buttons or hear
/// its keys.
struct PointCard: View {
    /// Fits the browser at its narrowest.
    static let width: CGFloat = WorkspaceLayout.browserMinWidth - 2 * Space.s8
    /// Out of the page's way, which works as usual then.
    static let recordingWidth: CGFloat = 128

    @ObservedObject var pointing: BrowserPointing
    @ChromeScheme private var scheme

    private var theme: ChromeTheme { ChromeTheme.active(scheme) }

    var body: some View {
        if let session = pointing.session {
            VStack(alignment: .leading, spacing: Space.s8) {
                if session.isRecording {
                    stop(session)
                } else if session.isClipShown, let clip = session.clip {
                    head("Clip \(PointNote.clock(clip.seconds))", session) { Image(systemName: "film").font(.icon(10)) }
                    note(clip.note, session)
                    if session.phase == .open {
                        Text("Sends pictures of the page as it was.")
                            .typeRamp(.label)
                            .foregroundStyle(theme.inkSecondaryColor)
                    }
                    foot(session)
                } else if let pick = session.selected {
                    head(pick.title, session) {
                        Text("\((session.picks.firstIndex(of: pick) ?? 0) + 1)").typeRamp(.label, .medium)
                    }
                    if !pick.dials.isEmpty { dials(pick, session) }
                    note(pick.note, session)
                    foot(session)
                } else {
                    HStack(spacing: Space.s8) {
                        // No room for it beside a clip, and by then it is known.
                        if session.clip == nil {
                            Text(session.picks.isEmpty ? "Click anything on the page" : "Click another")
                                .typeRamp(.body)
                                .foregroundStyle(theme.inkSecondaryColor)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        record(session)
                        if session.clip != nil { Spacer(minLength: 0) }
                        if session.canSend || session.phase == .sent { send(session) }
                    }
                    if let notice = session.notice { said(notice) }
                }
            }
            .foregroundStyle(Color(theme.ink))
            .padding(Space.s12)
            .frame(width: session.isRecording ? Self.recordingWidth : Self.width)
            .background {
                // DESIGN.md section 4: a card that floats free. On the shape, or each part inside casts its own.
                shape.fill(Color(theme.canvas)).shadow(
                    color: Color.black.opacity(WorkspaceLayout.composerModalShadowOpacity),
                    radius: WorkspaceLayout.composerModalShadowRadius,
                    y: WorkspaceLayout.composerModalShadowYOffset
                )
            }
            .overlay { shape.stroke(theme.ink(.composerRow), lineWidth: 1) }
            .onExitCommand { session.escape() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What to change on the page")
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.r12, style: .continuous) }

    private func head(_ title: String, _ session: PointSession, @ViewBuilder badge: () -> some View) -> some View {
        HStack(spacing: Space.s8) {
            badge()
                .foregroundStyle(.black)
                .frame(width: 24, height: 24)
                .background(WorkspaceLayout.composerSelectionAccent, in: Circle())
                .accessibilityHidden(true)
            Text(verbatim: title)
                .typeRamp(.body, .medium)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Remove") { session.remove() }
                .buttonStyle(PointButtonStyle(theme: theme))
                .disabled(session.phase != .open)
        }
    }

    private func dials(_ pick: PointPick, _ session: PointSession) -> some View {
        VStack(spacing: 1) {
            ForEach(Array(pick.dials.enumerated()), id: \.offset) { index, dial in
                PointDial(dial: dial, theme: theme) { session.turn(index, to: $0) } onReset: { session.reset(index) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.r8, style: .continuous))
        .disabled(session.phase != .open)
        .opacity(session.phase == .open ? 1 : 0.5)
    }

    private func note(_ text: String, _ session: PointSession) -> some View {
        PointNoteField(
            text: text, isOpen: session.phase == .open, ask: session.ask, hint: theme.inkSecondary,
            onChange: { session.write($0) }, onReturn: { session.send() }, onEscape: { session.escape() },
            onKeys: { session.tookKeys() }
        )
        .frame(height: 20)
        .padding(.horizontal, Space.s12)
        .padding(.vertical, Space.s8)
        .background(theme.ink(.composerRow), in: RoundedRectangle(cornerRadius: Radius.r8, style: .continuous))
        .opacity(session.phase == .open ? 1 : 0.5)
    }

    private func said(_ notice: String) -> some View {
        Text(verbatim: notice)
            .typeRamp(.label)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func foot(_ session: PointSession) -> some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            if let notice = session.notice { said(notice) }
            HStack {
                record(session)
                Spacer()
                send(session)
            }
        }
    }

    /// Records, or shows the clip there is.
    private func record(_ session: PointSession) -> some View {
        let isAgain = session.isClipShown || session.clip == nil
        return Button {
            if isAgain { session.record() } else { session.showClip() }
        } label: {
            HStack(spacing: Space.s4) {
                Circle().fill(Color(nsColor: .systemRed)).frame(width: 8, height: 8)
                Text(session.clip.map { isAgain ? "Record again" : "Clip \(PointNote.clock($0.seconds))" } ?? "Record")
            }
        }
        .buttonStyle(PointButtonStyle(theme: theme))
        .disabled(session.phase != .open)
    }

    private func stop(_ session: PointSession) -> some View {
        Button { session.stop() } label: {
            HStack(spacing: Space.s4) {
                Image(systemName: "stop.fill").font(.icon(10)).foregroundStyle(Color(nsColor: .systemRed))
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text("Stop \(PointNote.clock(session.elapsed))").monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PointButtonStyle(theme: theme))
    }

    private func send(_ session: PointSession) -> some View {
        Button(sendLabel(session)) { session.send() }
            .buttonStyle(PointButtonStyle(theme: theme, isMain: true))
            .disabled(!session.canSend && session.notice == nil)
    }

    private func sendLabel(_ session: PointSession) -> String {
        if session.phase == .sent { return session.notice != nil ? "Done" : pointing.copies ? "Copied" : "Sent" }
        var what: [String] = []
        if !session.picks.isEmpty { what.append("\(session.picks.count)") }
        if session.clip != nil { what.append("clip") }
        let all = what.joined(separator: " + ")
        return pointing.copies ? "Copy \(all)" : "Send \(all) ⏎"
    }
}

/// A dial as a row that fills with its value: press or drag anywhere on it,
/// or use the arrow keys. Double-click puts back the page's own value.
private struct PointDial: View {
    let dial: PointPick.Dial
    let theme: ChromeTheme
    let onTurn: (Double) -> Void
    let onReset: () -> Void

    private var share: Double {
        dial.high > dial.low ? min(max((dial.to - dial.low) / (dial.high - dial.low), 0), 1) : 0
    }

    private var value: String {
        dial.to.formatted(.number.grouping(.never).precision(.fractionLength(0...1)))
    }

    var body: some View {
        GeometryReader { row in
            ZStack(alignment: .leading) {
                Rectangle().fill(theme.ink(.row))
                Rectangle().fill(theme.ink(.composerRow)).frame(width: row.size.width * share)
                HStack {
                    Text(verbatim: dial.name).typeRamp(.body)
                    Spacer()
                    Text(verbatim: value).typeRamp(.monoLabel)
                }
                .padding(.horizontal, Space.s12)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard row.size.width > 0 else { return }
                onTurn(dial.low + Double(drag.location.x / row.size.width) * (dial.high - dial.low))
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onReset() })
        }
        .frame(height: 36)
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: onTurn(dial.to - dial.step)
            case .right, .up: onTurn(dial.to + dial.step)
            @unknown default: break
            }
        }
        .accessibilityElement()
        .accessibilityLabel(dial.name)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onTurn(dial.to + dial.step)
            case .decrement: onTurn(dial.to - dial.step)
            @unknown default: break
            }
        }
    }
}

private struct PointButtonStyle: ButtonStyle {
    let theme: ChromeTheme
    var isMain = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeRamp(.label, .medium)
            .foregroundStyle(Color(isMain ? theme.canvas : theme.ink))
            .padding(.horizontal, Space.s8)
            .frame(height: 24)
            .background(
                isMain ? Color(theme.ink) : theme.ink(.composerRow),
                in: RoundedRectangle(cornerRadius: Radius.r6, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.5)
    }
}

/// The note's field. AppKit's, since it has to take the keys from the page's
/// view each time something is picked.
private struct PointNoteField: NSViewRepresentable {
    static let longest = 280

    let text: String
    /// Whether it can still be changed.
    let isOpen: Bool
    /// Set while it should take the keys, a new one each time: SwiftUI
    /// updates nothing here that looks the same. It says when it has them.
    let ask: Int?
    /// The colour of "Add a note": the system's own is too faint here.
    let hint: NSColor
    let onChange: (String) -> Void
    let onReturn: () -> Void
    let onEscape: () -> Void
    let onKeys: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NoteField {
        let field = NoteField(string: text)
        field.setAccessibilityLabel("Note for the agent")
        field.font = TypeRole.body.nsFont()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NoteField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderAttributedString = NSAttributedString(
            string: "Add a note", attributes: [.font: TypeRole.body.nsFont(), .foregroundColor: hint]
        )
        field.onKeys = onKeys
        guard coordinator.asked != ask else { return }
        coordinator.asked = ask
        field.wantsKeys = ask != nil
    }

    /// Takes the keys once they are asked for and it is in the window, which
    /// can be some turns later.
    final class NoteField: NSTextField {
        var wantsKeys = false { didSet { takeKeys() } }
        var onKeys: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            takeKeys()
        }

        private func takeKeys() {
            guard wantsKeys, window != nil else { return }
            // Not in the middle of an update.
            DispatchQueue.main.async { [weak self] in
                guard let self, wantsKeys, let window else { return }
                wantsKeys = false
                onKeys()
                window.makeFirstResponder(self)
                currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PointNoteField
        /// The ask the field was last told of: SwiftUI can bring an old one again.
        var asked: Int?

        init(_ parent: PointNoteField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            // It has gone, though the field keeps the keys: Return puts the card away.
            guard parent.isOpen else { return field.stringValue = parent.text }
            if field.stringValue.count > PointNoteField.longest {
                field.stringValue = String(field.stringValue.prefix(PointNoteField.longest))
            }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            // Held down, it would also press what comes after Send.
            case #selector(NSResponder.insertNewline(_:)):
                // Only a key event can be asked, and VoiceOver sends Return without one.
                let key = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil }
                if key?.isARepeat != true { parent.onReturn() }
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape()
            default: return false
            }
            return true
        }
    }
}
