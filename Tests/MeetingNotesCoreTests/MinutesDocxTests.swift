// MinutesDocxTests.swift
//
// The Word export: a valid .docx package whose document holds the minutes' headings, lists,
// tables and inline styles, without the Mermaid map block.

import XCTest
@testable import MeetingNotesCore

final class MinutesDocxTests: XCTestCase {
    private let sample = """
    # Minuta: Sync de producto

    Reunión con **Ana** y *Santi* sobre el [plan](https://example.com/plan) & <fechas>.

    ## Decisiones
    - Lanzar el **viernes**
    - Usar `v2`

    1. Revisar el contrato

    | Tarea | Responsable |
    |---|---|
    | Enviar informe | Persona 1 |

    ## Mapa de decisiones
    ```mermaid
    graph TD
    A-->B
    ```
    """

    private func unzip(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("docx-(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("minutes.docx")
        try data.write(to: file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", file.path, "-d", dir.appendingPathComponent("x").path]
        try unzip.run(); unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0, "the archive must unzip cleanly")
        return dir
    }

    func testDocumentIsAValidWordPackageWithTheMinutesStructure() throws {
        let dir = try unzip(MinutesDocx.document(markdown: sample))
        let x = dir.appendingPathComponent("x")
        for part in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/styles.xml", "word/_rels/document.xml.rels"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: x.appendingPathComponent(part).path), part)
        }
        let document = try String(contentsOf: x.appendingPathComponent("word/document.xml"), encoding: .utf8)
        XCTAssertTrue(document.contains(#"<w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t xml:space="preserve">Minuta: Sync de producto</w:t>"#))
        XCTAssertTrue(document.contains(#"<w:pStyle w:val="Heading2"/>"#))
        XCTAssertTrue(document.contains(#"<w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Ana</w:t>"#))
        XCTAssertTrue(document.contains(#"<w:rPr><w:i/></w:rPr><w:t xml:space="preserve">Santi</w:t>"#))
        XCTAssertTrue(document.contains("&amp; "), "special characters are escaped")
        XCTAssertTrue(document.contains("&lt;fechas&gt;"), "inline HTML is kept as text")
        XCTAssertTrue(document.contains(#"<w:t xml:space="preserve">•</w:t>"#))
        XCTAssertTrue(document.contains(#"<w:t xml:space="preserve">1.</w:t>"#))
        XCTAssertEqual(document.components(separatedBy: "<w:tbl>").count - 1, 1)
        XCTAssertEqual(document.components(separatedBy: "<w:tr>").count - 1, 2, "the --- separator row is not a row")
        XCTAssertTrue(document.contains(#"<w:hyperlink r:id="rIdLink1">"#))
        XCTAssertFalse(document.contains("mermaid"))
        XCTAssertFalse(document.contains("Mapa de decisiones"), "the heading that only held the map goes too")
        let rels = try String(contentsOf: x.appendingPathComponent("word/_rels/document.xml.rels"), encoding: .utf8)
        XCTAssertTrue(rels.contains(#"Target="https://example.com/plan" TargetMode="External""#))
        XCTAssertNoThrow(try XMLDocument(contentsOf: x.appendingPathComponent("word/document.xml")))
        XCTAssertNoThrow(try XMLDocument(contentsOf: x.appendingPathComponent("word/styles.xml")))
    }

    func testTheSystemWordReaderOpensItAndReadsTheText() throws {
        let dir = try unzip(MinutesDocx.document(markdown: sample))
        let text = dir.appendingPathComponent("out.txt")
        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        convert.arguments = ["-convert", "txt", "-output", text.path, dir.appendingPathComponent("minutes.docx").path]
        try convert.run(); convert.waitUntilExit()
        XCTAssertEqual(convert.terminationStatus, 0)
        let plain = try String(contentsOf: text, encoding: .utf8)
        for piece in ["Minuta: Sync de producto", "Lanzar el viernes", "Revisar el contrato", "Enviar informe", "Persona 1"] {
            XCTAssertTrue(plain.contains(piece), piece)
        }
    }

    func testSameMinutesGiveTheSameBytes() {
        XCTAssertEqual(MinutesDocx.document(markdown: sample), MinutesDocx.document(markdown: sample))
    }

    func testFileNameDropsCharactersFinderRejects() {
        XCTAssertEqual(MinutesDocx.fileName(title: "Sync: Q1/Q2"), "Sync  Q1 Q2.docx")
        XCTAssertEqual(MinutesDocx.fileName(title: "  "), "minutes.docx")
    }

    func testCRCMatchesTheKnownValue() {
        XCTAssertEqual(StoredZip.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }
}
