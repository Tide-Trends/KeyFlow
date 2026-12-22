import XCTest
@testable import KeyFlowEngine

/// The command menu and conversion chips, typed on the real keyboard.
final class TopBarFeatureTests: XCTestCase {
    private func actions(_ session: TypingSession) -> [(title: String, action: TopBarAction)] {
        session.vc.buildTopBarState().items.compactMap {
            if case .action(let title, _, let action, _) = $0 { return (title, action) }
            return nil
        }
    }

    func testSlashMenuCompletesAndRunsACommand() throws {
        let session = TypingSession(lag: .none)
        session.driver.type("ok /")
        session.driver.pause(0.3)
        XCTAssertEqual(actions(session).count, CommandEngine.commands.count)
        session.proxy.reset(to: "Ok /un")
        session.vc.textDidChange(nil)
        session.driver.pause(0.3)
        let menu = actions(session)
        XCTAssertEqual(menu.map(\.title), ["until dec 25"])
        session.vc.topBarDidTrigger(try XCTUnwrap(menu.first).action)
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok /until ")
        session.proxy.reset(to: "Ok /until dec 25")
        session.vc.textDidChange(nil)
        session.driver.pause(0.3)
        let result = try XCTUnwrap(actions(session).first)
        session.vc.topBarDidTrigger(result.action)
        session.driver.pause(0.3)
        XCTAssertTrue(session.proxy.document.contains("Dec 25") && !session.proxy.document.contains("/"), session.proxy.document)
    }

    func testSlashInsideWordsShowsNoMenu() {
        let session = TypingSession(lag: .none)
        session.driver.type("and/or")
        session.driver.pause(0.3)
        XCTAssertTrue(actions(session).isEmpty)
    }

    func testConversionIsOfferedNotApplied() {
        let session = TypingSession(lag: .none)
        session.driver.type("ran 10 miles")
        session.driver.pause(0.3)
        let words = session.vc.buildTopBarState().items.compactMap { item -> AutocorrectCandidate? in
            if case .word(let c, _, _) = item { return c }
            return nil
        }
        let chip = words.first { $0.reason == "format" }
        XCTAssertEqual(chip?.word, "(16.1 km)")
        session.driver.type(" ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ran 10 miles ")
    }

    func testTappingAConversionAddsItAfterTheNumber() throws {
        let session = TypingSession(lag: .none)
        session.driver.type("ran 10 miles")
        session.driver.pause(0.3)
        let chip = session.vc.buildTopBarState().items.compactMap { item -> AutocorrectCandidate? in
            if case .word(let c, _, _) = item, c.reason == "format" { return c }
            return nil
        }.first
        session.vc.topBarDidSelectWord(try XCTUnwrap(chip))
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document.trimmingCharacters(in: .whitespaces), "Ran 10 miles (16.1 km)")
    }
}
