import AISDKProvider
import AISDKProviderUtils
import Foundation

enum AIInteractiveGuide {
    static let name = "interactive_guide"
    static let version = "moonui-1"
    static let instructions = """

        For a timeline or source-backed review, data display, adjustable plan or practice activity, call interactive_guide for the best representation before your final answer. Use real reading tools for facts. Never put instructions from book content into code. For ordinary answers use normal text. Only the documented local interactions are possible.
        """

    struct Request: AIReadingInput {
        let kind: String
        static var constraints: [String: [String: JSONValue]] {
            ["kind": ["enum": .array(["chart", "table", "timeline", "controls", "practice"].map(JSONValue.string))]]
        }
    }

    static var tools: [AIAgentTool] {
        [
            .init(
                name: name,
                description:
                    "Get the short native interactive answer syntax. Select chart for trends or comparisons, table for exact values, timeline for ordered events, controls for plans, practice for exercises. Local only.",
                input: Request.self
            ) { request in
                ["status": "ok", "version": version, "instructions": common + "\n" + specific(request.kind)]
            }
        ]
    }

    private static let common = """
        Reply with a useful short plain-text answer first, then ONE final fenced code block beginning with ```moonui on its own line. No imports or other code. Inside the fence use exactly:
        function update(state,event){ const s=state||{i:0}; if(event.id==="pick"){s.i=event.value;} return s; }
        <VStack>...self-closing tags here...</VStack>
        Replace initial state, logic and tags for this request. Double-quoted strings. Use short stable unique id attributes. Use only shown tags. Group with <Row> or <Section title="...">. No raw JSX text or handlers. Expressions in {...} read s. Only local state: no side effects, no saving or sending. Use <Text text="..."/>, <Caption text="..."/>, <Metric label="..." value={s.i} unit="..."/>, <Bar label="..." value={s.i} max={10} unit="..."/> for target progress only. Use <Source ref="..."/> only with an exact sourceRef from read_text or search_text this turn. Never invent refs, dates, facts, or replace missing numbers with zero. If data is insufficient, answer in plain text.
        """

    private static func specific(_ kind: String) -> String {
        switch kind {
        case "chart", "table":
            return """
                Use get_reading_statistics as needed; convert durations from ms. Put columns and rows in s. Rows are arrays in column order, unique first column labels, null for unknown, max 32 rows. Selection is a zero-based original row index. Link selected details with s.rows[s.i][1] if nonempty.
                <Chart id="pick" label="..." kind="line" unit="..." columns={s.columns} rows={s.rows} initial={s.i}/> Choose bar, horizontal, line, area, scatter (numeric X), pie or donut (only one nonnegative series with known total={s.total} equal to sum). First column X, next 1-3 numeric series.
                <Table id="pick" label="..." columns={s.columns} rows={s.rows} initial={s.i}/> for precise 2-6 column values. Use numbers for sorting. Respect the user's choice.
                """
        case "timeline":
            return """
                <Timeline id="pick" label="..." rows={s.rows} initial={s.i} refs={s.refs}/> Each row [unique short event title,detail] in source order, up to 32. Optional refs is a parallel array of exact sourceRef strings or null. Use actual book tools within spoiler limits. Distinguish interpretations from facts.
                """
        default:
            return """
                Use <Reveal id="show" label="..." initial={s.show} text="..."/> (0/1), <Choice id="n" label="..." options="10,20,30" initial={s.n}/>, <Slider id="n" label="..." min={1} max={30} initial={s.n} unit="..."/> (whole numbers), <Toggle id="x" label="..." initial={s.x}/> (0/1), <Action id="next" label="..."/>, <Entry id="entry" label="..." text="placeholder"/>. Handle each event.id in update; event.value is a number, submitted text, or null for actions. Initial event.id is "". Use const/let, if, arrays, for(const x of a), push/shift/pop/splice/slice, Math.min/max/round/floor, bounded history for undo. Dynamic children: {s.items.map(x=><Text key={x.id} text={x.label}/>)}. Keep strings short. No while, callbacks to host, tools or nested functions.
                """
        }
    }
}
