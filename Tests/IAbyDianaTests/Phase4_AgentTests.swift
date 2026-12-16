import XCTest
@testable import IAbyDiana

/// Phase 4 — agent : analyse des réponses des API (hors ligne) + un test réseau réel.
final class Phase4_AgentTests: XCTestCase {

    func testParsesWikipediaResponse() throws {
        let json = """
        {"pages":[{"id":1,"key":"Tour_Eiffel","title":"Tour Eiffel","excerpt":"La <span class=\\"searchmatch\\">tour</span> Eiffel","description":"tour de Paris"}]}
        """
        let r = try WebTools.parseWikipedia(Data(json.utf8), lang: "fr")
        XCTAssertEqual(r.first?.title, "Tour Eiffel")
        XCTAssertEqual(r.first?.url, "https://fr.wikipedia.org/wiki/Tour_Eiffel")
        XCTAssertEqual(r.first?.snippet, "tour de Paris — La tour Eiffel")
    }

    func testParsesInstantAnswer() throws {
        let json = #"{"Heading":"Licorne","AbstractText":"Créature légendaire.","AbstractURL":"https://fr.wikipedia.org/wiki/Licorne"}"#
        let r = try WebTools.parseInstantAnswer(Data(json.utf8), query: "licorne")
        XCTAssertEqual(r.first?.snippet, "Créature légendaire.")
        let empty = try WebTools.parseInstantAnswer(Data(#"{"AbstractText":""}"#.utf8), query: "x")
        XCTAssertTrue(empty.isEmpty)
    }

    func testParsesCommonsEvenWithNonStringMetadata() throws {
        let json = """
        {"query":{"pages":{"12":{"title":"File:Unicorn.jpg","imageinfo":[{"url":"https://upload.wikimedia.org/u.jpg",
        "thumburl":"https://upload.wikimedia.org/t.jpg","extmetadata":{"LicenseShortName":{"value":"CC BY-SA 4.0"},
        "Artist":{"value":"<a href='x'>Jane</a>"},"ImageWidth":{"value":4000}}}]}}}}
        """
        let r = try WebTools.parseCommons(Data(json.utf8))
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.license, "CC BY-SA 4.0")
        XCTAssertEqual(r.first?.author, "Jane")
        XCTAssertEqual(r.first?.title, "Unicorn.jpg")
    }

    func testImageSubjectStripsRequestWords() {
        XCTAssertEqual(WebTools.imageSubject("Cherche une image de licorne rose"), "licorne rose")
        XCTAssertEqual(WebTools.imageSubject("Trouve des informations sur la tour Eiffel ?"), "la tour eiffel")
    }

    func testIntentRouter() {
        XCTAssertTrue(IntentRouter.wantsImages("Montre-moi une photo de chat"))
        XCTAssertFalse(IntentRouter.wantsImages("Quelle est la capitale du Maroc ?"))
    }

    /// Test réseau réel (nécessite Internet sur l'iPhone).
    func testLiveWikipediaSearch() async throws {
        do {
            let r = try await WebTools.search("tour Eiffel")
            XCTAssertFalse(r.isEmpty)
        } catch let e as URLError {
            throw XCTSkip("Pas de réseau : \(e.localizedDescription)")
        }
    }

    @MainActor
    func testAgentAlwaysHasABrain() {
        let brain = AgentFactory.make()
        XCTAssertFalse(brain.name.isEmpty)
    }
}
