import sys
p='macos/Sources/Features/Ghostties/WorkspaceViewContainer.swift'
s=open(p).read()
a='''        case .browserProbe(let name):
            let responder'''
assert s.count(a)==1
s=s.replace(a,'''        case .browserProbe(let name) where name.hasPrefix("point:"):
            return probePoint(String(name.dropFirst(6)))
        case .browserProbe(let name):
            let responder''')
s+='''

// PROBE ONLY: drives the picker in the running app, with input the page can't tell from a hand.
extension WorkspaceViewContainer {
    static var probeNotes: [String] = []
    func probePoint(_ order: String) -> [String: Any] {
        let parts = order.split(separator: "|", maxSplits: 2).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let session = browserPointing.session
        switch parts[0] {
        case "start", "end": browserTogglePointing()
        case "click", "wheel":
            guard let page = activeCEFView else { break }
            let isWheel = parts[0] == "wheel"
            page.run("Runtime.evaluate", ["expression": "(()=>{const r=document.querySelector('\\(arg)').getBoundingClientRect();return JSON.stringify([r.x+r.width/2,r.y+r.height/2])})()", "returnByValue": true]) { result in
                guard let text = (result?["result"] as? [String: Any])?["value"] as? String,
                      let at = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Double] else {
                    Self.probeNotes.append("no place for \\(arg): \\(String(describing: result))"); return
                }
                var event: [String: Any] = ["x": at[0], "y": at[1], "button": "none", "type": "mouseMoved"]
                page.run("Input.dispatchMouseEvent", event) { _ in
                    if isWheel {
                        event["type"] = "mouseWheel"; event["deltaX"] = 0; event["deltaY"] = 240
                        page.run("Input.dispatchMouseEvent", event) { Self.probeNotes.append("wheel \\($0 != nil)") }
                        return
                    }
                    event["type"] = "mousePressed"; event["button"] = "left"; event["clickCount"] = 1
                    page.run("Input.dispatchMouseEvent", event) { _ in
                        event["type"] = "mouseReleased"
                        page.run("Input.dispatchMouseEvent", event) { Self.probeNotes.append("clicked \\(arg) \\($0 != nil)") }
                    }
                }
            }
        case "turn":
            let value = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
            if let index = session?.selected?.dials.firstIndex(where: { $0.name == arg }) { session?.turn(index, to: value) } else { Self.probeNotes.append("no dial \\(arg)") }
        case "note": (window?.firstResponder as? NSTextView)?.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "record": session?.record()
        case "stop": session?.stop()
        case "send": session?.send()
        case "done": browserPointing.end()
        default: break
        }
        let after = browserPointing.session
        return [
            "order": order, "script": BrowserPointing.script?.count ?? -1, "on": browserPointing.isOn,
            "picks": after?.picks.map { "\\($0)" } ?? [], "selected": after?.selectedID.map { "\\($0)" } ?? "",
            "recording": after?.isRecording ?? false, "clip": after?.clip.map { "\\($0)" } ?? "",
            "notice": after?.notice ?? "", "phase": after.map { "\\($0.phase)" } ?? "",
            "url": activeCEFView?.currentURL ?? "", "notes": Self.probeNotes,
            "responder": window?.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "nil",
        ]
    }
}
'''
open(p,'w').write(s)
