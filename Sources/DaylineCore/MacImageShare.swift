#if os(macOS)
import Foundation

/// A minimal snapshot for Share's task picker. Never publish task bodies or images.
struct MacImageTarget: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let list: String

    static func available(in projection: Projection) -> [Self] {
        projection.query(TaskFilter()).map {
            Self(id: $0.id, title: String($0.title.prefix(180)),
                 list: projection.records[$0.listID]?.title ?? "收集箱")
        }.sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    static func publish(_ tasks: [Self], in directory: URL) throws {
        let file = directory.appendingPathComponent("MacShare.targets")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(tasks)
        if (try? Data(contentsOf: file)) != data {
            try data.write(to: file, options: .atomic)
        }
    }

    static func read(in directory: URL) throws -> [Self] {
        let data = try Data(contentsOf: directory.appendingPathComponent("MacShare.targets"))
        return try JSONDecoder().decode([Self].self, from: data)
    }
}
#endif
