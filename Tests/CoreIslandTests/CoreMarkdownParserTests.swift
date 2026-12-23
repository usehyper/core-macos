import Testing
@testable import CoreIsland

@Suite("Core message Markdown")
struct CoreMarkdownParserTests {
    @Test("parses paragraphs, lists, and fenced code as distinct blocks")
    func parsesRichBlocks() {
        let source = """
        Here is the plan:

        - Inspect the project
        - Build the app

        1. Run tests
        2. Verify runtime

        ```swift
        let core = "ready"
        ```
        """

        #expect(CoreMarkdownParser.parse(source) == [
            .paragraph("Here is the plan:"),
            .unorderedList(["Inspect the project", "Build the app"]),
            .orderedList(start: 1, items: ["Run tests", "Verify runtime"]),
            .code(language: "swift", text: "let core = \"ready\""),
        ])
    }

    @Test("preserves inline Markdown inside semantic blocks")
    func preservesInlineMarkdown() {
        let source = """
        ## Result

        > Core keeps **evidence** visible.

        ---

        Use `Open Dir` next.
        """

        #expect(CoreMarkdownParser.parse(source) == [
            .heading(level: 2, text: "Result"),
            .quote("Core keeps **evidence** visible."),
            .divider,
            .paragraph("Use `Open Dir` next."),
        ])
    }

    @Test("parses pipe tables without exposing Markdown separators")
    func parsesTable() {
        let source = """
        | Step | Status | Evidence |
        | :--- | :---: | ---: |
        | Inspect Core | Complete | `observe_system` |
        | Verify runtime | Pending | HTTP 200 |
        """

        #expect(CoreMarkdownParser.parse(source) == [
            .table(
                headers: ["Step", "Status", "Evidence"],
                rows: [
                    ["Inspect Core", "Complete", "`observe_system`"],
                    ["Verify runtime", "Pending", "HTTP 200"],
                ]
            ),
        ])
    }

    @Test("keeps ordinary pipe prose as a paragraph")
    func doesNotInventTableWithoutSeparator() {
        let source = "Core | Mac\nStill ordinary prose."

        #expect(CoreMarkdownParser.parse(source) == [
            .paragraph("Core | Mac\nStill ordinary prose."),
        ])
    }
}
