import Foundation

/// A release version: numeric components plus an optional prerelease suffix.
/// Parses `v0.2.0`, `0.2.0`, `1.2` (= `1.2.0`) and `1.0.0-beta.2` (which sorts before `1.0.0`).
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// At least three numbers; trailing zeros beyond the third are dropped so `1.2.0.0 == 1.2.0`.
    public let components: [Int]
    public let prerelease: String?

    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) } // build metadata
        var prerelease: String?
        if let dash = text.firstIndex(of: "-") {
            let suffix = String(text[text.index(after: dash)...])
            guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }) else { return nil }
            prerelease = suffix
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count < 3 { numbers.append(0) }
        while numbers.count > 3, numbers.last == 0 { numbers.removeLast() }
        components = numbers
        self.prerelease = prerelease
    }

    public var description: String {
        components.map(String.init).joined(separator: ".") + (prerelease.map { "-" + $0 } ?? "")
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, _): return false // a release is never older than anything with the same numbers
        case (_?, nil): return true
        case (let left?, let right?): return precedes(left, right)
        }
    }

    /// SemVer prerelease precedence: dot-separated identifiers, numeric ones compared numerically
    /// and before alphanumeric ones; a shorter list of equal identifiers comes first.
    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.split(separator: ".")
        let right = rhs.split(separator: ".")
        for (a, b) in zip(left, right) where a != b {
            switch (Int(a), Int(b)) {
            case (let x?, let y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a < b
            }
        }
        return left.count < right.count
    }
}
