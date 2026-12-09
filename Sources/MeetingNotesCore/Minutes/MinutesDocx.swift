// MinutesDocx.swift
//
// Writes the minutes as a Word document (.docx) that looks like the Minutes tab: headings,
// paragraphs, bullet and numbered items, tables, code, and bold, italics and links inside them.
// The Mermaid map block is left out, as in the tab. The package is built here (Office Open XML
// in a stored ZIP), because the system's own Word writer flattens tables into plain text.

import Foundation

public enum MinutesDocx {
    /// The .docx bytes for this Markdown.
    public static func document(markdown: String) -> Data {
        var body = Body()
        for block in MarkdownBlock.parse(markdown) { body.add(block) }
        var zip = StoredZip()
        zip.add("[Content_Types].xml", contentTypes)
        zip.add("_rels/.rels", packageRels)
        zip.add("word/document.xml", documentXML(body.xml))
        zip.add("word/styles.xml", styles)
        zip.add("word/_rels/document.xml.rels", documentRels(body.links))
        return zip.data
    }

    /// A file name for the export: the meeting title without characters Finder or Word reject.
    public static func fileName(title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "minutes" : String(cleaned.prefix(120))) + ".docx"
    }

    // MARK: Body

    private struct Body {
        var xml = ""
        var links: [String] = []

        mutating func add(_ block: MarkdownBlock) {
            switch block {
            case .heading(let level, let text):
                paragraph(style: "Heading\(min(max(level, 1), 3))", runs(text))
            case .paragraph(let text):
                paragraph(style: nil, runs(text))
            case .listItem(let marker, let text):
                paragraph(style: "ListItem", "<w:r><w:t xml:space=\"preserve\">\(escape(marker))</w:t></w:r><w:r><w:tab/></w:r>" + runs(text))
            case .code(let text):
                let lines = text.components(separatedBy: "\n").map { "<w:t xml:space=\"preserve\">\(escape($0))</w:t>" }
                paragraph(style: "Code", "<w:r>" + lines.joined(separator: "<w:br/>") + "</w:r>")
            case .table(let rows):
                table(rows)
            }
        }

        private mutating func paragraph(style: String?, _ content: String) {
            let props = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
            xml += "<w:p>\(props)\(content)</w:p>"
        }

        private mutating func table(_ rows: [[String]]) {
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return }
            let border = "w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\""
            xml += "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders>"
                + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) \(border)/>" }.joined()
                + "</w:tblBorders><w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/>"
                + "<w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
                + String(repeating: "<w:gridCol w:w=\"\(9406 / columns)\"/>", count: columns) + "</w:tblGrid>"
            for (index, row) in rows.enumerated() {
                let header = index == 0
                xml += "<w:tr>" + (header ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
                for column in 0..<columns {
                    let cell = column < row.count ? row[column] : ""
                    let shade = header ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>" : ""
                    xml += "<w:tc><w:tcPr><w:tcW w:w=\"0\" w:type=\"auto\"/>\(shade)</w:tcPr>"
                        + "<w:p><w:pPr><w:pStyle w:val=\"TableText\"/></w:pPr>\(runs(cell, bold: header))</w:p></w:tc>"
                }
                xml += "</w:tr>"
            }
            xml += "</w:tbl><w:p><w:pPr><w:pStyle w:val=\"TableText\"/></w:pPr></w:p>"
        }

        /// Inline Markdown as Word runs: bold, italics, code and links.
        private mutating func runs(_ markdown: String, bold forceBold: Bool = false) -> String {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let parsed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
            var out = ""
            for run in parsed.runs {
                let text = String(parsed[run.range].characters)
                guard !text.isEmpty else { continue }
                let intent = run.inlinePresentationIntent ?? []
                let link = run.link.flatMap { url in ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? url : nil }
                let code = intent.contains(.code)
                // Word's schema fixes the order: style, fonts, bold, italics, strike, shading.
                var props = link != nil ? "<w:rStyle w:val=\"Hyperlink\"/>" : ""
                if code { props += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>" }
                if forceBold || intent.contains(.stronglyEmphasized) { props += "<w:b/>" }
                if intent.contains(.emphasized) { props += "<w:i/>" }
                if intent.contains(.strikethrough) { props += "<w:strike/>" }
                if code { props += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F3F4F6\"/>" }
                let pieces = text.components(separatedBy: "\n").map { "<w:t xml:space=\"preserve\">\(escape($0))</w:t>" }
                let run = "<w:r>" + (props.isEmpty ? "" : "<w:rPr>\(props)</w:rPr>") + pieces.joined(separator: "<w:br/>") + "</w:r>"
                if let link {
                    links.append(link.absoluteString)
                    out += "<w:hyperlink r:id=\"rIdLink\(links.count)\">\(run)</w:hyperlink>"
                } else {
                    out += run
                }
            }
            return out
        }
    }

    /// XML-escaped text without the control characters XML 1.0 forbids.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t": out += " "
            default:
                if scalar.value < 0x20 || (0xFFFE...0xFFFF).contains(scalar.value) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: Package parts

    private static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let wNS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let rNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private static let contentTypes = header + """
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
    <Default Extension="xml" ContentType="application/xml"/>\
    <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
    <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>\
    </Types>
    """

    private static let packageRels = header + """
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
    </Relationships>
    """

    private static func documentRels(_ links: [String]) -> String {
        var rels = "<Relationship Id=\"rIdStyles\" Type=\"\(rNS)/styles\" Target=\"styles.xml\"/>"
        for (index, link) in links.enumerated() {
            rels += "<Relationship Id=\"rIdLink\(index + 1)\" Type=\"\(rNS)/hyperlink\" Target=\"\(escape(link))\" TargetMode=\"External\"/>"
        }
        return header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>"
    }

    private static func documentXML(_ body: String) -> String {
        // US Letter with 2.5 cm margins.
        header + "<w:document xmlns:w=\"\(wNS)\" xmlns:r=\"\(rNS)\"><w:body>\(body)"
            + "<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgMar w:top=\"1417\" w:right=\"1417\" w:bottom=\"1417\" w:left=\"1417\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr>"
            + "</w:body></w:document>"
    }

    private static func paragraphStyle(_ id: String, _ name: String, basedOn: String? = "Normal", next: String? = nil,
                                       pPr: String, rPr: String) -> String {
        "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>"
            + (basedOn.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "") + (next.map { "<w:next w:val=\"\($0)\"/>" } ?? "")
            + "<w:qFormat/><w:pPr>\(pPr)</w:pPr><w:rPr>\(rPr)</w:rPr></w:style>"
    }

    private static let styles: String = {
        let font = "<w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:eastAsia=\"Calibri\" w:cs=\"Calibri\"/>"
        let mono = "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>"
        let ink = "<w:color w:val=\"1F2328\"/>"
        return header + "<w:styles xmlns:w=\"\(wNS)\">"
            + "<w:docDefaults><w:rPrDefault><w:rPr>\(font)<w:sz w:val=\"22\"/><w:szCs w:val=\"22\"/><w:lang w:val=\"es-ES\"/></w:rPr></w:rPrDefault>"
            + "<w:pPrDefault><w:pPr><w:spacing w:after=\"120\" w:line=\"276\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/><w:rPr>\(ink)</w:rPr></w:style>"
            + paragraphStyle("Heading1", "heading 1", next: "Normal",
                             pPr: "<w:keepNext/><w:spacing w:before=\"0\" w:after=\"200\"/><w:outlineLvl w:val=\"0\"/>",
                             rPr: "<w:b/>\(ink)<w:sz w:val=\"36\"/><w:szCs w:val=\"36\"/>")
            + paragraphStyle("Heading2", "heading 2", next: "Normal",
                             pPr: "<w:keepNext/><w:spacing w:before=\"280\" w:after=\"100\"/><w:outlineLvl w:val=\"1\"/>",
                             rPr: "<w:b/>\(ink)<w:sz w:val=\"28\"/><w:szCs w:val=\"28\"/>")
            + paragraphStyle("Heading3", "heading 3", next: "Normal",
                             pPr: "<w:keepNext/><w:spacing w:before=\"200\" w:after=\"80\"/><w:outlineLvl w:val=\"2\"/>",
                             rPr: "<w:b/>\(ink)<w:sz w:val=\"24\"/><w:szCs w:val=\"24\"/>")
            + paragraphStyle("ListItem", "List Item",
                             pPr: "<w:tabs><w:tab w:val=\"left\" w:pos=\"567\"/></w:tabs><w:spacing w:after=\"60\"/><w:ind w:left=\"567\" w:hanging=\"340\"/>",
                             rPr: "")
            + paragraphStyle("TableText", "Table Text", pPr: "<w:spacing w:after=\"0\"/>", rPr: "")
            + paragraphStyle("Code", "Code",
                             pPr: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F3F4F6\"/><w:spacing w:after=\"120\" w:line=\"240\" w:lineRule=\"auto\"/>",
                             rPr: "\(mono)<w:sz w:val=\"19\"/><w:szCs w:val=\"19\"/>")
            + "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
            + "</w:styles>"
    }()
}

/// A ZIP archive with stored (uncompressed) entries, enough for an Office package.
struct StoredZip {
    private var entries = Data()
    private var central = Data()
    private var count: UInt16 = 0

    /// The whole archive: the entries, the central directory and the end record.
    var data: Data {
        var record = Data()
        record.le32(0x0605_4b50); record.le16(0); record.le16(0); record.le16(count); record.le16(count)
        record.le32(UInt32(central.count)); record.le32(UInt32(entries.count)); record.le16(0)
        return entries + central + record
    }

    mutating func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

    mutating func add(_ name: String, _ content: Data) {
        let nameData = Data(name.utf8)
        let crc = StoredZip.crc32(content)
        let offset = UInt32(entries.count)
        // DOS time 00:00, date 1980-01-01: the file carries no clock, so equal input gives equal bytes.
        entries.le32(0x0403_4b50); entries.le16(20); entries.le16(0x0800); entries.le16(0); entries.le16(0); entries.le16(0x21)
        entries.le32(crc); entries.le32(UInt32(content.count)); entries.le32(UInt32(content.count))
        entries.le16(UInt16(nameData.count)); entries.le16(0)
        entries.append(nameData); entries.append(content)

        central.le32(0x0201_4b50); central.le16(20); central.le16(20); central.le16(0x0800); central.le16(0)
        central.le16(0); central.le16(0x21); central.le32(crc)
        central.le32(UInt32(content.count)); central.le32(UInt32(content.count))
        central.le16(UInt16(nameData.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
        central.le32(0); central.le32(offset)
        central.append(nameData)
        count += 1
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
        return ~crc
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
