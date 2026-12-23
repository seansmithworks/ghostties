import AppKit
import GhosttiesCore
import SwiftUI
import XCTest
@testable import Ghostty

/// PROBE ONLY: draws the card and prints it, for a look at it.
@MainActor
final class PointCardShots: XCTestCase {
    private final class FakePage: NSView, PageDevTools {
        var waiting: (@MainActor ([String: Any]?) -> Void)?
        func run(_ method: String, _ params: [String: Any], done: @escaping @MainActor ([String: Any]?) -> Void) {
            switch method {
            case "Page.getFrameTree": done(["frameTree": ["frame": ["id": "main"]]])
            case "Page.createIsolatedWorld": done(["executionContextId": 1])
            default: if params["expression"] as? String == "ghosttiesPoint.next()" { waiting = done } else { done([:]) }
            }
        }
        func say(_ message: String) { let done = waiting; waiting = nil; done?(["result": ["value": message]]) }
    }

    func testShots() throws {
        for (name, scheme) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let page = FakePage(frame: NSRect(x: 0, y: 0, width: 342, height: 560))
            let window = NSWindow(contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme)
            let pointing = BrowserPointing()
            let card = NSHostingView(rootView: PointCard(pointing: pointing).padding(24).background(Color(nsColor: .windowBackgroundColor)))
            window.contentView = page
            page.addSubview(card)
            window.orderFrontRegardless()
            func shoot(_ step: String) {
                for _ in 0..<4 { card.setFrameSize(card.fittingSize); card.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(card.bounds.width * 2), pixelsHigh: Int(card.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
                rep.size = card.bounds.size
                card.cacheDisplay(in: card.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/shot-\(name)-\(step).png"))
            }
            pointing.start(on: page, copies: false) { _, _, done in done("It’s typed in the terminal. Press Return there to send it.") }
            page.say(#"{"type":"place","url":"http://localhost/","width":342}"#)
            shoot("1-hint")
            page.say(#"{"type":"picked","low":false,"pick":{"id":"a","tag":"button","text":"Save offline","selector":"button.save","page":"http://localhost/","dials":[{"name":"Text","property":"font-size","low":12,"high":24,"step":1,"from":14,"to":14},{"name":"Padding","property":"padding-block","low":4,"high":20,"step":1,"from":9,"to":9},{"name":"Corners","property":"border-radius","low":0,"high":26,"step":1,"from":10,"to":10}]}}"#)
            pointing.session?.turn(2, to: 22)
            pointing.session?.write("Rounder, like the others.")
            shoot("2-picked")
            pointing.session?.record()
            shoot("3-recording")
            pointing.session?.stop()
            shoot("4-clip")
            pointing.session?.escape()
            shoot("4b-away")
            pointing.session?.showClip()
            pointing.session?.send()
            shoot("5-notice")
            pointing.end()
            window.close()
        }
    }
}
