/// Semantic version order, prereleases included: 0.1.0-beta.3 < 0.1.0-beta.10 < 0.1.0 < 0.1.1.
/// (`String.compare(options: .numeric)` puts 0.1.0-beta.9 after 0.1.0.)
public enum ReleaseVersion {
    /// `candidate` is a later release than `current`. A leading "v" or "windows-v" is ignored.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(parse(candidate), parse(current)) > 0
    }

    private typealias Parsed = (core: [Int], prerelease: [String])

    private static func parse(_ text: String) -> Parsed {
        var text = Substring(text)
        if let v = text.lastIndex(of: "v"), text[..<v].allSatisfy({ !$0.isNumber }) { text = text[text.index(after: v)...] }
        let main = text.split(separator: "+", maxSplits: 1).first ?? ""  // build metadata doesn't count
        let parts = main.split(separator: "-", maxSplits: 1)
        let core = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        return (core, prerelease)
    }

    private static func compare(_ a: Parsed, _ b: Parsed) -> Int {
        for i in 0..<max(a.core.count, b.core.count) {
            let x = i < a.core.count ? a.core[i] : 0, y = i < b.core.count ? b.core[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        // Same core: the release beats its prereleases.
        if a.prerelease.isEmpty || b.prerelease.isEmpty {
            return a.prerelease.isEmpty == b.prerelease.isEmpty ? 0 : (a.prerelease.isEmpty ? 1 : -1)
        }
        for i in 0..<max(a.prerelease.count, b.prerelease.count) {
            guard i < a.prerelease.count else { return -1 }  // fewer identifiers sort first
            guard i < b.prerelease.count else { return 1 }
            let x = a.prerelease[i], y = b.prerelease[i]
            if x == y { continue }
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n ? -1 : 1
            case (_?, nil): return -1  // numeric identifiers sort before words
            case (nil, _?): return 1
            case (nil, nil): return x < y ? -1 : 1
            }
        }
        return 0
    }
}
