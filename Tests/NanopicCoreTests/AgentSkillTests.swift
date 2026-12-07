import XCTest
@testable import NanopicAgent
@testable import NanopicCore

/// `nanopic --skill` が出す SKILL.md（AgentSkill）
final class AgentSkillTests: XCTestCase {
    /// ツールを足したら、スキルの一覧の見出しのどこかに入れる（「その他」に落ちないように）。消したツールの名前も残さない
    func testEveryToolIsGrouped() {
        let grouped = AgentSkill.groups.flatMap(\.tools)
        XCTAssertEqual(grouped.count, Set(grouped).count, "同じツールが 2 つの見出しに入っている")
        XCTAssertEqual(Set(grouped), Set(AgentSkill.catalog.keys))
        // アプリを起動しなくても作れるツール（コア）は、全部説明がある
        let core = AgentToolbox(editor: Editor(width: 8, height: 8)).tools.map(\.name)
        XCTAssertTrue(Set(core).isSubset(of: Set(AgentSkill.catalog.keys)))
    }

    /// Agent Skills の決まり（https://agentskills.io/specification）に合う frontmatter
    func testFrontmatter() throws {
        let md = AgentSkill.markdown(version: "9.9.9")
        XCTAssertTrue(md.hasPrefix("---\nname: nanopic\ndescription: \""))
        let name = AgentSkill.name
        XCTAssertTrue((1...64).contains(name.count))
        XCTAssertNil(name.range(of: "[^a-z0-9-]", options: .regularExpression))
        XCTAssertTrue((1...1024).contains(AgentSkill.description.count))
        XCTAssertTrue(md.contains("nanopic-version: \"9.9.9\""))
        // 本文は 500 行まで（長くなったら一覧を別のファイルに分ける）
        XCTAssertLessThan(md.components(separatedBy: "\n").count, 500)
        XCTAssertFalse(md.contains("### その他"))
        XCTAssertTrue(md.contains(AgentToolbox.instructions))
    }

    func testSummaryKeepsParentheses() {
        XCTAssertEqual(AgentSkill.summary("書き出す（レイヤーだけ。リグは入らない）。ほか"), "書き出す（レイヤーだけ。リグは入らない）。")
        XCTAssertEqual(AgentSkill.summary("句点なし"), "句点なし")
    }

    func testYAMLQuoted() {
        XCTAssertEqual(AgentSkill.yamlQuoted("a: \"b\" \\"), "\"a: \\\"b\\\" \\\\\"")
    }
}
