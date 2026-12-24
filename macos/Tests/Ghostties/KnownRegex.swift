import Foundation

extension NSRegularExpression {
    /// A pattern written in the source: a bad one is a bug in the test, so it
    /// traps with the pattern named.
    static func known(pattern: String, options: Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("bad pattern \(pattern): \(error)")
        }
    }
}
