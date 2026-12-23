import AppKit
import SwiftUI

final class Session: ObservableObject {
    var picks: [String: String] = [:]; var selected: String?
    var asks = 0; var wantsKeys = false
    func select(_ id: String) { if picks[id] == nil { picks[id] = "" }; selected = id; asks += 1; wantsKeys = true; objectWillChange.send() }
    func write(_ t: String) { guard let s = selected, picks[s] != t else { return }; picks[s] = t; print("      write", s, t); objectWillChange.send() }
}
final class NoteField: NSTextField {
    var wantsKeys = false { didSet { takeKeys() } }
    var onKeys: () -> Void = {}
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); takeKeys() }
    private func takeKeys() {
        guard wantsKeys, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, wantsKeys, let window else { return }
            wantsKeys = false; onKeys()
            print("      take, field", stringValue, "editor", currentEditor()?.string ?? "nil")
            window.makeFirstResponder(self)
            currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
            print("      took, field", stringValue, "editor", currentEditor()?.string ?? "nil")
        }
    }
}
struct Field: NSViewRepresentable {
    let kind: String; let text: String; let asks: Int; let wantsKeys: Bool; let onChange: (String) -> Void; let onKeys: () -> Void
    func makeCoordinator() -> C { C(self) }
    func makeNSView(context: Context) -> NSTextField {
        let f = kind == "old" ? NSTextField(string: text) : NoteField(string: text)
        f.usesSingleLineMode = true; f.cell?.isScrollable = true; f.isBordered = false; f.delegate = context.coordinator; return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {
        let c = context.coordinator; c.parent = self
        print("      update text '\(text)' field '\(f.stringValue)' wants \(wantsKeys) asks \(asks)")
        if f.stringValue != text { f.stringValue = text; if kind == "editor" { f.currentEditor()?.string = text } }
        print("      set, field '\(f.stringValue)' editor '\(f.currentEditor()?.string ?? "nil")'")
        if kind != "bare" { f.placeholderAttributedString = NSAttributedString(string: "Add a note", attributes: [.font: NSFont.systemFont(ofSize: 13)]) }
        if let n = f as? NoteField {
            if kind == "asks" { if c.asks != asks { c.asks = asks; n.wantsKeys = true } } else { n.onKeys = onKeys; n.wantsKeys = wantsKeys }
            return
        }
        guard c.asks != asks else { return }; c.asks = asks
        DispatchQueue.main.async { [weak f] in guard let f, let w = f.window else { return }; w.makeFirstResponder(f) }
    }
    final class C: NSObject, NSTextFieldDelegate {
        var parent: Field; var asks: Int?; init(_ p: Field) { parent = p }
        func controlTextDidChange(_ n: Notification) { parent.onChange((n.object as! NSTextField).stringValue) }
    }
}
struct Card: View {
    @ObservedObject var s: Session; let kind: String
    var body: some View {
        if let id = s.selected { Field(kind: kind, text: s.picks[id] ?? "", asks: s.asks, wantsKeys: s.wantsKeys, onChange: { s.write($0) }, onKeys: { s.wantsKeys = false }).frame(width: 200, height: 20) } else { Text("hint") }
    }
}
@MainActor func go() {
    for kind in ["old", "asks", "keys", "bare", "editor"] {
        let s = Session(); let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; let v = NSView(); w.contentView = v; let h = NSHostingView(rootView: Card(s: s, kind: kind)); h.frame = v.bounds; v.addSubview(h)
        func settle() { for _ in 0..<3 { v.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03)) } }
        var editor: NSTextView? { w.firstResponder as? NSTextView }
        settle(); s.select("a"); settle()
        print(kind, "first editor", editor != nil)
        editor?.insertText("Rounder", replacementRange: NSRange(location: NSNotFound, length: 0))
        s.select("b"); settle()
        print("RESULT", kind, "editor after b: '\(editor?.string ?? "nil")'", s.picks)
        w.close()
    }
}
_ = NSApplication.shared
MainActor.assumeIsolated { go() }
