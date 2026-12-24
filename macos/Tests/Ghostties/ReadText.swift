extension String {
    /// Text Vision read off a render, with the Cyrillic letters it takes for
    /// their Latin lookalikes put back: "run npm test?" at 12pt comes out as
    /// "run \u{43F}pm test?", even with English as its only language.
    var withLatinLookalikes: String {
        let latin: [Character: Character] = [
            "\u{430}": "a", "\u{435}": "e", "\u{456}": "i", "\u{43E}": "o", "\u{43F}": "n",
            "\u{440}": "p", "\u{441}": "c", "\u{443}": "y", "\u{445}": "x",
        ]
        return String(map { latin[$0] ?? $0 })
    }
}
