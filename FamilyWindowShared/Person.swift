import Foundation

/// Mirrors `Person` in packages/shared/src/caption.ts — `{ name, relationship }`,
/// exactly what `GET /api/v1/content/known-people` returns and `POST /api/v1/content`'s
/// `meta.people` expects. Kept in the shared target so both the container app
/// (not used there today) and the Share Extension see the identical shape.
struct Person: Codable, Identifiable, Hashable {
    var name: String
    var relationship: String

    var id: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
}

struct KnownPeopleResponse: Codable {
    var people: [Person]
}
