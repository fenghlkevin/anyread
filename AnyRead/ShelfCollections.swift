import Foundation

struct ShelfCollection: Codable, Identifiable {
    var id = UUID()
    var name: String
}

struct ShelfCollections: Codable {
    var groups: [ShelfCollection] = []
    var assignments: [Book.ID: UUID] = [:]
    fileprivate var favorites: Set<Book.ID>?

    func isFavorite(_ bookID: Book.ID) -> Bool {
        favorites?.contains(bookID) == true
    }

    mutating func toggleFavorite(_ bookID: Book.ID) {
        var updated = favorites ?? []
        if !updated.insert(bookID).inserted { updated.remove(bookID) }
        favorites = updated
    }

    func canUseName(_ name: String, excluding id: UUID? = nil) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !groups.contains {
            $0.id != id && Self.nameKey($0.name) == Self.nameKey(name)
        }
    }

    mutating func setName(_ name: String, for id: UUID?) {
        guard canUseName(name, excluding: id) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id {
            if let index = groups.firstIndex(where: { $0.id == id }) { groups[index].name = name }
        } else {
            groups.append(ShelfCollection(name: name))
        }
    }

    mutating func remove(_ id: UUID) {
        groups.removeAll { $0.id == id }
        assignments = assignments.filter { $0.value != id }
    }

    fileprivate static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct ShelfCollectionChanges: Codable, Equatable, Sendable {
    private struct Revision: Codable, Comparable, Sendable {
        let date: Date
        let id: UUID

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private struct Change<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        let value: Value
        let revision: Revision
    }

    private struct Group: Codable, Equatable, Sendable {
        let name: String
        let createdAt: Date
    }

    private var groups: [UUID: Change<Group?>] = [:]
    private var assignments: [Book.ID: Change<UUID?>] = [:]
    private var favorites: [Book.ID: Change<Bool>] = [:]
    private var removals: [Book.ID: Change<Bool>]?
    private var bookTitles: [Book.ID: Change<String>]?

    var isEmpty: Bool {
        groups.isEmpty && assignments.isEmpty && favorites.isEmpty
            && removals?.isEmpty != false && bookTitles?.isEmpty != false
    }
    var collections: ShelfCollections { projection().shelf }
    var removedBookIDs: Set<Book.ID> { Set((removals ?? [:]).filter { $0.value.value }.keys) }

    func title(for id: Book.ID) -> String? { bookTitles?[id]?.value }

    mutating func setTitle(_ title: String, for id: Book.ID) {
        let change = Change(value: title, revision: nextRevision())
        if bookTitles == nil { bookTitles = [:] }
        bookTitles?[id] = change
    }

    mutating func setRemoved(_ removed: Bool, for id: Book.ID) {
        guard (removals?[id]?.value ?? false) != removed else { return }
        let change = Change(value: removed, revision: nextRevision())
        if removals == nil { removals = [:] }
        removals?[id] = change
    }

    mutating func migrate(_ legacy: ShelfCollections, editedAt date: Date) {
        let revision = Revision(date: date, id: UUID())
        for (index, group) in legacy.groups.enumerated() {
            let createdAt = Date.distantPast.addingTimeInterval(Double(index))
            groups[group.id] = Change(value: Group(name: group.name, createdAt: createdAt), revision: revision)
        }
        let groupIDs = Set(legacy.groups.map(\.id))
        for (bookID, groupID) in legacy.assignments where groupIDs.contains(groupID) {
            assignments[bookID] = Change(value: groupID, revision: revision)
        }
        for bookID in legacy.favorites ?? [] {
            favorites[bookID] = Change(value: true, revision: revision)
        }
    }

    mutating func edit(_ edit: (inout ShelfCollections) -> Void) {
        let (original, aliases) = projection()
        var updated = original
        edit(&updated)

        let revision = nextRevision()
        let previousNames = Dictionary(uniqueKeysWithValues: original.groups.map { ($0.id, $0.name) })
        let names = Dictionary(uniqueKeysWithValues: updated.groups.map { ($0.id, $0.name) })
        for id in Set(aliases.keys).union(names.keys) {
            let visibleID = aliases[id] ?? id
            let name = names[visibleID]
            if name != previousNames[visibleID] {
                let createdAt = groups[id]?.value?.createdAt ?? revision.date
                let group = name.map { Group(name: $0, createdAt: createdAt) }
                groups[id] = Change(value: group, revision: revision)
            }
        }
        for id in Set(original.assignments.keys).union(updated.assignments.keys)
            where original.assignments[id] != updated.assignments[id] {
            assignments[id] = Change(value: updated.assignments[id], revision: revision)
        }
        let previousFavorites = original.favorites ?? []
        let nextFavorites = updated.favorites ?? []
        for id in previousFavorites.symmetricDifference(nextFavorites) {
            favorites[id] = Change(value: nextFavorites.contains(id), revision: revision)
        }
    }

    mutating func merge(_ remote: Self) {
        groups.merge(remote.groups) { $0.revision < $1.revision ? $1 : $0 }
        assignments.merge(remote.assignments) { $0.revision < $1.revision ? $1 : $0 }
        favorites.merge(remote.favorites) { $0.revision < $1.revision ? $1 : $0 }
        if let remoteRemovals = remote.removals {
            if removals == nil { removals = [:] }
            removals?.merge(remoteRemovals) { $0.revision < $1.revision ? $1 : $0 }
        }
        if let remoteTitles = remote.bookTitles {
            if bookTitles == nil { bookTitles = [:] }
            bookTitles?.merge(remoteTitles) { $0.revision < $1.revision ? $1 : $0 }
        }
    }

    private func nextRevision() -> Revision {
        // An edit must supersede changes already seen from devices with a faster clock.
        let dates = [groups.values.map(\.revision.date).max(),
                     assignments.values.map(\.revision.date).max(),
                     favorites.values.map(\.revision.date).max(),
                     removals?.values.map(\.revision.date).max(),
                     bookTitles?.values.map(\.revision.date).max()]
        let latest = dates.compactMap { $0 }.max() ?? .distantPast
        return Revision(date: max(Date(), latest.addingTimeInterval(0.001)), id: UUID())
    }

    private func projection() -> (shelf: ShelfCollections, aliases: [UUID: UUID]) {
        var shelf = ShelfCollections()
        var aliases: [UUID: UUID] = [:]
        var groupIDsByName: [String: UUID] = [:]
        let orderedGroups = groups.compactMap { id, change in change.value.map { (id, $0) } }
            .sorted { lhs, rhs in
                if lhs.1.createdAt != rhs.1.createdAt { return lhs.1.createdAt < rhs.1.createdAt }
                return lhs.0.uuidString < rhs.0.uuidString
            }
        // Independently created categories with the same name share one shelf entry.
        for (id, group) in orderedGroups {
            let key = ShelfCollections.nameKey(group.name)
            if let canonicalID = groupIDsByName[key] {
                aliases[id] = canonicalID
            } else {
                groupIDsByName[key] = id
                aliases[id] = id
                shelf.groups.append(ShelfCollection(id: id, name: group.name))
            }
        }
        shelf.assignments = assignments.compactMapValues { change in
            change.value.flatMap { aliases[$0] }
        }
        shelf.favorites = Set(favorites.filter { $0.value.value }.keys)
        return (shelf, aliases)
    }
}
