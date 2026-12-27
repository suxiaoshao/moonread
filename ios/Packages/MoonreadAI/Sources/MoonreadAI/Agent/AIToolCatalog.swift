import AISDKProvider
import AISDKProviderUtils
import Foundation

/// Request-local discovery changes what the model can ask for, never what the host permits.
struct AIToolCatalog {
    enum Group: String, CaseIterable {
        case library, reading, statistics, proposals, media

        static func group(for name: String) -> Group? {
            switch name {
            case "list_shelf", "list_filter_values": .library
            case "list_marks": .reading
            case "get_reading_statistics", "get_current_time": .statistics
            case "propose_book_filter", "propose_note", "propose_bookmark", "propose_cover", "propose_library_organization",
                "propose_book_metadata":
                .proposals
            case "web_search", "search_cover", "generate_image": .media
            default: nil
            }
        }
    }

    struct Request: AIReadingInput {
        let topics: [String]
        static var constraints: [String: [String: JSONValue]] {
            [
                "topics": [
                    "type": "array", "minItems": 1, "maxItems": 3, "uniqueItems": true,
                    "items": ["type": "string", "enum": .array(Group.allCases.map { .string($0.rawValue) })],
                ]
            ]
        }
        func validate() throws {
            guard (1...3).contains(topics.count), Set(topics).count == topics.count,
                topics.allSatisfy({ Group(rawValue: $0) != nil })
            else { throw AIToolError("invalid_argument", field: "topics") }
        }
    }

    static let name = "discover"
    static var discover: AIAgentTool {
        AIAgentTool(
            name: name,
            description:
                "Load groups starting next step for this task: library (shelves, filter values), reading (bookmarks, notes), statistics (time, reading stats), proposals (reviewable changes, editable filters), media (configured web, cover search, images). No data access or permission.",
            input: Request.self
        ) { request in
            ["topics": request.topics.sorted()]
        }
    }

    private var groups = Set<Group>()
    private var recipient: AIDataSharingConsent.Destination?
    private(set) var active: [String] = []

    mutating func receive(_ output: JSONValue) {
        groups.formUnion((output.object["topics"]?.strings ?? []).compactMap(Group.init(rawValue:)))
    }

    @MainActor mutating func select(_ tools: [AIAgentTool], for config: AIAgentConfiguration) -> [AIAgentTool] {
        if recipient != config.sharingDestination || !config.supportsTools {
            groups.removeAll()
            recipient = config.sharingDestination
        }
        let selected =
            config.supportsTools
            ? tools.filter { tool in
                tool.enabled() && (Group.group(for: tool.name).map(groups.contains) ?? true)
            }.sorted { $0.name < $1.name } : []
        active = selected.map(\.name)
        return selected
    }
}
