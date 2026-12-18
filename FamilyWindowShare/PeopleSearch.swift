import Foundation

/// Ported 1:1 from apps/web/src/lib/peopleSearch.ts, so "Find someone…" behaves identically to
/// the web app's own people picker — word-start matching, not substring: "gran" matches
/// "granddaughter", "jane" matches "Mary Jane".
enum PeopleSearch {
    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func matchesWordStart(_ text: String, query: String) -> Bool {
        let q = normalize(query)
        if q.isEmpty { return true }
        return normalize(text)
            .split(whereSeparator: { $0.isWhitespace })
            .contains { $0.hasPrefix(q) }
    }

    /// A blank query returns no results — the caller shows the recents grid instead, same as
    /// the web app.
    static func search(_ people: [Person], query: String) -> [Person] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return people.filter { matchesWordStart($0.name, query: query) || matchesWordStart($0.relationship, query: query) }
    }

    static func hasExactNameMatch(_ people: [Person], query: String) -> Bool {
        let q = normalize(query)
        if q.isEmpty { return true }
        return people.contains { normalize($0.name) == q }
    }
}
