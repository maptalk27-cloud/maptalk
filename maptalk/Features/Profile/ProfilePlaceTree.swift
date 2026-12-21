import Foundation

/// One immutable index per presentation. Search also sees the ancestors that
/// are skipped when the user's entire history falls inside a single region.
struct ProfilePlaceTree {
    struct Node: Identifiable {
        let id: Int
        let title: String
        let context: String
        let level: Level
        let alias: String
        var records: Set<String> = []
        var children: [Int] = []

        func matches(_ query: String) -> Bool {
            title.localizedStandardContains(query) || (!alias.isEmpty && alias.localizedStandardContains(query))
        }
    }

    enum Level: Int { case country, state, city }
    private struct Key: Hashable {
        let parent: Int?
        let level: Level
        let name: String
    }
    struct Row: Identifiable {
        let id: Int
        let depth: Int
    }

    private(set) var nodes: [Node] = []
    private var roots: [Int] = []
    private var searchOrder: [Int] = []

    init(entries: [ProfileEntry], regions: [String: PlaceRegion]) {
        var index: [Key: Int] = [:]
        for entry in entries {
            guard let point = entry.coordinate, let region = regions[CityResolver.key(point)] else { continue }
            let parts: [(Level, String?, String?)] = [
                (.country, region.country, region.countryCode),
                (.state, region.state, nil),
                (.city, region.city, nil)
            ]
            var parent: Int?
            var path: [String] = []
            for (level, raw, alias) in parts {
                guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty, name != path.last else { continue }
                let key = Key(parent: parent, level: level, name: name.lowercased())
                let id: Int
                if let known = index[key] {
                    id = known
                } else {
                    id = nodes.count
                    index[key] = id
                    nodes.append(Node(id: id, title: name, context: path.reversed().joined(separator: ", "),
                                      level: level, alias: alias ?? ""))
                    // Only a country can start a geographic path.
                    if let parent { nodes[parent].children.append(id) }
                    else if level == .country { roots.append(id) }
                }
                nodes[id].records.insert(entry.id)
                parent = id
                path.append(name)
            }
        }
        let labels = nodes.map(\.title)
        func ordered(_ a: Int, _ b: Int) -> Bool {
            labels[a].localizedStandardCompare(labels[b]) == .orderedAscending
        }
        searchOrder = nodes.indices.sorted { a, b in
            nodes[a].level == nodes[b].level ? ordered(a, b) : nodes[a].level.rawValue < nodes[b].level.rawValue
        }
        roots.sort(by: ordered)
        for i in nodes.indices { nodes[i].children.sort(by: ordered) }
        // Skip a common prefix only when the next level covers every record.
        while roots.count == 1, let id = roots.first, let next = completeChildren(id) {
            roots = next
        }
        for i in nodes.indices {
            if nodes[i].children.count == 1, let single = nodes[i].children.first,
               nodes[single].level == .state, let next = completeChildren(single) {
                nodes[i].children = next
            }
        }
    }

    private func completeChildren(_ id: Int) -> [Int]? {
        let node = nodes[id]
        return !node.children.isEmpty && node.children.reduce(0, { $0 + nodes[$1].records.count }) == node.records.count
            ? node.children : nil
    }

    func rows(query: String, expanded: Set<Int>) -> [Row] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            return searchOrder.filter { nodes[$0].matches(text) }.map { Row(id: $0, depth: 0) }
        }
        var result: [Row] = []
        func append(_ ids: [Int], depth: Int) {
            for id in ids {
                result.append(Row(id: id, depth: depth))
                if expanded.contains(id) { append(nodes[id].children, depth: depth + 1) }
            }
        }
        append(roots, depth: 0)
        return result
    }
}
