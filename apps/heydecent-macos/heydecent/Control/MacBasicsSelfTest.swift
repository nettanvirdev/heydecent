import AppKit
import Foundation
import PDFKit

/// `-selftest mac`: Mac info, apps, files and converting (in a scratch folder), and tool search in requests.
enum MacBasicsSelfTest {
    @MainActor
    static func run() async -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") { ok = SelfTest.check(name, pass, detail) && ok }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HeyDecent-mac-test-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let info = await MacBasics.info()
        check("mac: info has RAM, macOS and storage", info.contains("Memory (RAM):") && info.contains("macOS:") && info.contains("Storage:"), info.replacingOccurrences(of: "\n", with: " | "))
        check("mac: running apps include Finder", MacBasics.apps(["which": "running"]).contains("Finder"))
        check("mac: installed apps include Safari", MacBasics.apps(["which": "installed", "query": "safari"]).contains("Safari"))

        // A small image to convert.
        let png = dir.appendingPathComponent("dot.png")
        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 40, height: 20).fill(); image.unlockFocus()
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: png) }
        try? "hello from a text file".write(to: dir.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let list = await MacBasics.files(["action": "list", "path": dir.path])
        check("files: list a folder", list.ok && list.text.contains("note.txt") && list.text.contains("dot.png"))
        let read = await MacBasics.files(["action": "read", "path": dir.appendingPathComponent("note.txt").path])
        check("files: read text", read.ok && read.text == "hello from a text file")

        let toPDF = MacBasics.convert(["action": "images_to_pdf", "inputs": [png.path, png.path]])
        let pdf = dir.appendingPathComponent("dot.pdf")
        check("convert: images to a PDF", toPDF.ok && PDFDocument(url: pdf)?.pageCount == 2, toPDF.text)
        let again = MacBasics.convert(["action": "images_to_pdf", "inputs": [png.path]])
        check("convert: never overwrites", again.ok && fm.fileExists(atPath: dir.appendingPathComponent("dot 2.pdf").path) && PDFDocument(url: pdf)?.pageCount == 2)
        let merged = MacBasics.convert(["action": "merge_pdfs", "inputs": [pdf.path, dir.appendingPathComponent("dot 2.pdf").path], "name": "all"])
        check("convert: merge PDFs", merged.ok && PDFDocument(url: dir.appendingPathComponent("all.pdf"))?.pageCount == 3, merged.text)
        let pages = MacBasics.convert(["action": "pdf_to_images", "inputs": [pdf.path]])
        check("convert: PDF to page images", pages.ok && fm.fileExists(atPath: dir.appendingPathComponent("dot page 2.png").path), pages.text)
        let resized = MacBasics.convert(["action": "resize_image", "inputs": [png.path], "width": 20, "format": "jpg"])
        let small = NSImageRep(contentsOf: dir.appendingPathComponent("dot 20w.jpg"))
        check("convert: resize an image", resized.ok && small?.pixelsWide == 20, resized.text)
        check("convert: missing files are refused", !MacBasics.convert(["action": "merge_pdfs", "inputs": ["/nope/a.pdf", "/nope/b.pdf"]]).ok)

        // Tool search: deferred tools carry defer_loading and the search tool is added; small sets don't.
        func tool(_ name: String) -> AgentTool {
            AgentTool(serverID: UUID(), serverName: "S", name: name, qualifiedName: name, description: "d", inputSchema: Data(#"{"type":"object"}"#.utf8), readOnly: true)
        }
        var request = LLMRequest(model: "claude-haiku-5-5", system: "s", messages: [], tools: [tool("web_search"), tool("a"), tool("b")])
        request.deferredTools = ["a", "b"]
        let tools = AnthropicProvider.body(for: request).json["tools"] as? [[String: Any]] ?? []
        let deferred = tools.filter { $0["defer_loading"] as? Bool == true }.compactMap { $0["name"] as? String }
        check("tool search: deferred tools load on demand", Set(deferred) == ["a", "b"] && tools.contains { $0["type"] as? String == "tool_search_tool_bm25_20251119" })
        request.deferredTools = []
        let plain = AnthropicProvider.body(for: request).json["tools"] as? [[String: Any]] ?? []
        check("tool search: off for small tool sets", plain.count == 3 && !plain.contains { $0["defer_loading"] != nil })
        check("tool search: only past the threshold", Brain.deferAbove >= 20)
        let weather = AgentTool(serverID: UUID(), serverName: "OpenWeather", name: "current_weather", qualifiedName: "w", description: "Current weather for coordinates.", inputSchema: Data(), readOnly: true)
        let docs = AgentTool(serverID: UUID(), serverName: "Context7", name: "get_docs", qualifiedName: "c", description: "Library documentation.", inputSchema: Data(), readOnly: true)
        let picked = Brain.relevantServers(for: "what's the weather in dhaka right now?", among: [weather, docs])
        check("tool search: the question's servers stay loaded", picked == [weather.serverID])
        check("tool search: unrelated questions load none up front", Brain.relevantServers(for: "tell me a joke", among: [weather, docs]).isEmpty)
        return ok
    }
}
