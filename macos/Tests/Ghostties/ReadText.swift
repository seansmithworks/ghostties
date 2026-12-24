import AppKit
import Vision
import XCTest

/// Lower-cased text Vision reads in `rep`, upscaled 3x first so 11pt type
/// survives a 1x headless backing store.
///
/// Fails the test when nothing is read (macOS 27 can be missing the OCR
/// models), so a "no Approve" check never passes on a blind reader. Pass
/// `mayBeBlank` only for a render with no text to read, beside a read of the
/// same view that has some.
func readText(in rep: NSBitmapImageRep?, mayBeBlank: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> String {
    guard let cg = rep?.cgImage,
          let ctx = CGContext(
              data: nil, width: cg.width * 3, height: cg.height * 3, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        XCTFail("no bitmap to read text from", file: file, line: line)
        return ""
    }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    guard let big = ctx.makeImage() else {
        XCTFail("no upscaled image to read text from", file: file, line: line)
        return ""
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(cgImage: big, options: [:]).perform([request])
    } catch {
        XCTFail("Vision could not read the render: \(error)", file: file, line: line)
        return ""
    }
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    let text = lines.joined(separator: "\n").lowercased().withLatinLookalikes
    if text.isEmpty && !mayBeBlank {
        XCTFail("Vision read no text in the render", file: file, line: line)
    }
    return text
}

private extension String {
    /// Text Vision read off a render, with the Cyrillic letters it takes for
    /// their Latin lookalikes put back: "run npm test?" at 12pt comes out as
    /// "run \u{43F}pm test?", even with English as its only language.
    var withLatinLookalikes: String {
        let latin: [Character: Character] = [
            "\u{430}": "a", "\u{435}": "e", "\u{456}": "i", "\u{43E}": "o", "\u{43F}": "n",
            "\u{440}": "p", "\u{441}": "c", "\u{443}": "y", "\u{445}": "x",
            "\u{475}": "v", "\u{501}": "d", "\u{433}": "r",
        ]
        return String(map { latin[$0] ?? $0 })
    }
}
