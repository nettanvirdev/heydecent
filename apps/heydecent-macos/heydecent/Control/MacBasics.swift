import AppKit
import Foundation
import IOKit.ps
import PDFKit
import UniformTypeIdentifiers

// Built-in Mac tools that need no clicking and no screenshot: what this Mac is, its apps, its files,
// and converting PDFs and images. All local and instant; converting only ever writes new files.

enum MacBasics {
    // MARK: Info

    /// The hardware summary from System Information, read once in the background (it takes a moment).
    @MainActor private static var hardware: [String: String] = [:]

    @MainActor static func warmUp() {
        guard hardware.isEmpty else { return }
        Task {
            let result = await AppleScriptRunner.run("/usr/sbin/system_profiler", ["SPHardwareDataType", "-json"], timeout: 10)
            guard result.ok, let data = result.output.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let item = (json["SPHardwareDataType"] as? [[String: Any]])?.first else { return }
            var out: [String: String] = [:]
            for (key, value) in item { if let s = value as? String { out[key] = s } }
            hardware = out
        }
    }

    @MainActor static func info() async -> String {
        if hardware.isEmpty {
            warmUp()
            for _ in 0..<20 where hardware.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
        }
        var lines: [String] = []
        let model = [hardware["machine_name"], hardware["machine_model"].map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        if !model.isEmpty { lines.append("Model: \(model)") }
        if let chip = hardware["chip_type"] ?? sysctl("machdep.cpu.brand_string") { lines.append("Chip: \(chip)") }
        if let cores = hardware["number_processors"] { lines.append("Cores: \(cores.replacingOccurrences(of: "proc ", with: "")) (total:performance:efficiency)") }
        lines.append("Memory (RAM): \(hardware["physical_memory"] ?? ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))")
        let v = ProcessInfo.processInfo.operatingSystemVersion
        lines.append("macOS: \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
        if let disk = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = disk.volumeTotalCapacity, let free = disk.volumeAvailableCapacityForImportantUsage {
            let f = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            lines.append("Storage: \(f(Int64(total))) total, \(f(free)) free")
        }
        if let battery = batteryLine() { lines.append(battery) }
        let screens = NSScreen.screens.map { s in "\(s.localizedName) \(Int(s.frame.width))×\(Int(s.frame.height)) pt" }
        if !screens.isEmpty { lines.append("Displays: \(screens.joined(separator: ", "))") }
        let up = Int(ProcessInfo.processInfo.systemUptime)
        lines.append("Up for: \(up / 86400)d \(up % 86400 / 3600)h \(up % 3600 / 60)m")
        return lines.joined(separator: "\n")
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func batteryLine() -> String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) == true
            let plugged = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return "Battery: \(current * 100 / max)%\(charging ? ", charging" : plugged ? ", plugged in" : ", on battery")"
        }
        return nil
    }

    // MARK: Apps

    @MainActor static func apps(_ args: [String: Any]) -> String {
        let which = (args["which"] as? String ?? "running").lowercased()
        let query = (args["query"] as? String ?? "").lowercased()
        func matches(_ name: String) -> Bool { query.isEmpty || name.lowercased().contains(query) }
        var parts: [String] = []
        if which != "installed" {
            let me = ProcessInfo.processInfo.processIdentifier
            let running = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
                .compactMap(\.localizedName).filter(matches).sorted()
            let front = ComputerControl.frontApp()?.localizedName
            parts.append("Running (\(running.count)): \(running.joined(separator: ", "))" + (front.map { ". In front: \($0)." } ?? ""))
        }
        if which != "running" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var names: Set<String> = []
            for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", home + "/Applications"] {
                for item in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where item.hasSuffix(".app") {
                    names.insert(String(item.dropLast(4)))
                }
            }
            let installed = names.filter(matches).sorted()
            parts.append("Installed (\(installed.count)): \(installed.prefix(300).joined(separator: ", "))")
        }
        return parts.joined(separator: "\n")
    }

    // MARK: Files

    static func path(_ raw: String?) -> URL? {
        guard var p = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
        if p.hasPrefix("~") { p = FileManager.default.homeDirectoryForCurrentUser.path + p.dropFirst() }
        let short = ["desktop": "Desktop", "documents": "Documents", "downloads": "Downloads", "home": ""]
        if let folder = short[p.lowercased()] { p = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder).path }
        return URL(fileURLWithPath: p).standardizedFileURL
    }

    static func files(_ args: [String: Any]) async -> (ok: Bool, text: String) {
        let action = (args["action"] as? String ?? "list").lowercased()
        let fm = FileManager.default
        switch action {
        case "find":
            guard let query = args["query"] as? String, !query.isEmpty else { return (false, "Say what to look for (query).") }
            let scope = path(args["path"] as? String) ?? fm.homeDirectoryForCurrentUser
            // Spotlight, by name (fast, already indexed).
            let result = await AppleScriptRunner.run("/usr/bin/mdfind", ["-onlyin", scope.path, "-name", query], timeout: 8)
            let hits = result.output.split(separator: "\n").map(String.init).filter { !$0.contains("/Library/") && !$0.contains("/.") }
            if hits.isEmpty { return (true, "Nothing named like \"\(query)\" in \(tilde(scope)).") }
            return (true, "\(hits.count) found\(hits.count > 30 ? " (first 30)" : ""):\n" + hits.prefix(30).map(tilde).joined(separator: "\n"))
        case "list":
            guard let url = path(args["path"] as? String) else { return (false, "Say which folder (path), e.g. ~/Downloads.") }
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                return (false, "Can't open \(tilde(url)).")
            }
            let sorted = items.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            let lines = sorted.prefix(60).map { item -> String in
                let v = try? item.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true { return item.lastPathComponent + "/" }
                return item.lastPathComponent + (v?.fileSize.map { "  (\(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)))" } ?? "")
            }
            return (true, "\(tilde(url)) has \(items.count) items, newest first\(items.count > 60 ? " (first 60)" : ""):\n" + lines.joined(separator: "\n"))
        case "read":
            guard let url = path(args["path"] as? String), fm.fileExists(atPath: url.path) else { return (false, "That file doesn't exist.") }
            return readText(url)
        case "info":
            guard let url = path(args["path"] as? String),
                  let attrs = try? fm.attributesOfItem(atPath: url.path) else { return (false, "That file doesn't exist.") }
            let size = (attrs[.size] as? Int64).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            let modified = (attrs[.modificationDate] as? Date).map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "?"
            let kind = UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? url.pathExtension
            var line = "\(url.lastPathComponent): \(kind), \(size), changed \(modified)"
            if let pdf = PDFDocument(url: url) { line += ", \(pdf.pageCount) pages" }
            if let image = NSImageRep(contentsOf: url) { line += ", \(image.pixelsWide)×\(image.pixelsHigh) px" }
            return (true, line)
        case "reveal":
            guard let url = path(args["path"] as? String), fm.fileExists(atPath: url.path) else { return (false, "That file doesn't exist.") }
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return (true, "Showed \(url.lastPathComponent) in Finder.")
        default:
            return (false, "Unknown action. Use list, find, read, info or reveal.")
        }
    }

    /// Text from a file: plain text and code, PDFs, Word/RTF/HTML documents.
    static func readText(_ url: URL, limit: Int = 30_000) -> (ok: Bool, text: String) {
        var text: String?
        if url.pathExtension.lowercased() == "pdf", let pdf = PDFDocument(url: url) {
            text = pdf.string
        } else if ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "webarchive"].contains(url.pathExtension.lowercased()) {
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 20_000_000 {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        guard let text, !text.isEmpty else { return (false, "Can't read text from \(url.lastPathComponent) (not a text, PDF or document file).") }
        return (true, String(text.prefix(limit)) + (text.count > limit ? "\n\n(Cut here: the file goes on.)" : ""))
    }

    private static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
    private static func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    // MARK: Converting (always to new files)

    static func convert(_ args: [String: Any]) -> (ok: Bool, text: String) {
        let action = (args["action"] as? String ?? "").lowercased()
        let inputs = ((args["inputs"] as? [String]) ?? (args["input"] as? String).map { [$0] } ?? []).compactMap(path)
        guard let first = inputs.first else { return (false, "Give the input file(s) (inputs).") }
        for url in inputs where !FileManager.default.fileExists(atPath: url.path) {
            return (false, "\(url.lastPathComponent) doesn't exist.")
        }
        let folder = first.deletingLastPathComponent()
        let base = first.deletingPathExtension().lastPathComponent
        switch action {
        case "pdf_to_text":
            let read = readText(first, limit: 5_000_000)
            guard read.ok else { return read }
            let out = unique(folder, base, "txt")
            do { try read.text.write(to: out, atomically: true, encoding: .utf8) } catch { return (false, error.localizedDescription) }
            return (true, "Saved the text as \(tilde(out)).")
        case "merge_pdfs":
            guard inputs.count >= 2 else { return (false, "Give two or more PDFs to merge.") }
            let merged = PDFDocument()
            for url in inputs {
                guard let doc = PDFDocument(url: url) else { return (false, "\(url.lastPathComponent) isn't a PDF.") }
                for i in 0..<doc.pageCount { if let page = doc.page(at: i) { merged.insert(page, at: merged.pageCount) } }
            }
            let out = unique(folder, (args["name"] as? String) ?? "\(base) merged", "pdf")
            return merged.write(to: out) ? (true, "Merged \(inputs.count) PDFs (\(merged.pageCount) pages) into \(tilde(out)).") : (false, "Couldn't save the merged PDF.")
        case "images_to_pdf":
            let doc = PDFDocument()
            for url in inputs {
                guard let image = NSImage(contentsOf: url), let page = PDFPage(image: image) else { return (false, "\(url.lastPathComponent) isn't an image.") }
                doc.insert(page, at: doc.pageCount)
            }
            let out = unique(folder, (args["name"] as? String) ?? base, "pdf")
            return doc.write(to: out) ? (true, "Made a \(doc.pageCount)-page PDF: \(tilde(out)).") : (false, "Couldn't save the PDF.")
        case "pdf_to_images":
            guard let doc = PDFDocument(url: first) else { return (false, "\(first.lastPathComponent) isn't a PDF.") }
            var saved: [String] = []
            for i in 0..<min(doc.pageCount, 50) {
                guard let page = doc.page(at: i) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let image = page.thumbnail(of: CGSize(width: bounds.width * 2, height: bounds.height * 2), for: .mediaBox)
                let out = unique(folder, "\(base) page \(i + 1)", "png")
                if save(image, to: out, type: .png) { saved.append(out.lastPathComponent) }
            }
            return saved.isEmpty ? (false, "Couldn't save the pages.") : (true, "Saved \(saved.count) page images in \(tilde(folder)): \(saved.prefix(5).joined(separator: ", "))\(saved.count > 5 ? "…" : "").")
        case "resize_image", "convert_image":
            let format = (args["format"] as? String)?.lowercased() ?? first.pathExtension.lowercased()
            let types: [String: UTType] = ["png": .png, "jpg": .jpeg, "jpeg": .jpeg, "heic": .heic, "tiff": .tiff, "gif": .gif]
            guard let type = types[format] else { return (false, "Formats: png, jpg, heic, tiff, gif.") }
            var done: [String] = []
            for url in inputs {
                guard var image = NSImage(contentsOf: url) else { return (false, "\(url.lastPathComponent) isn't an image.") }
                if action == "resize_image" {
                    guard let width = ComputerControl.number(args["width"]), width > 0 else { return (false, "Give the new width in pixels.") }
                    image = resized(image, width: width)
                }
                let name = url.deletingPathExtension().lastPathComponent + (action == "resize_image" ? " \(Int(ComputerControl.number(args["width"]) ?? 0))w" : "")
                let out = unique(url.deletingLastPathComponent(), name, format == "jpeg" ? "jpg" : format)
                if save(image, to: out, type: type) { done.append(out.lastPathComponent) }
            }
            return done.isEmpty ? (false, "Couldn't save the images.") : (true, "Saved \(done.joined(separator: ", ")) next to the originals.")
        default:
            return (false, "Unknown action. Use pdf_to_text, merge_pdfs, images_to_pdf, pdf_to_images, resize_image or convert_image.")
        }
    }

    /// A file name that doesn't exist yet ("name.pdf", then "name 2.pdf"…): nothing is ever overwritten.
    static func unique(_ folder: URL, _ name: String, _ ext: String) -> URL {
        var url = folder.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    /// Exactly `width` pixels wide (drawing into an image on a Retina screen would double it).
    private static func resized(_ image: NSImage, width: Double) -> NSImage {
        guard let rep = image.representations.first, rep.pixelsWide > 0 else { return image }
        let w = Int(width.rounded()), h = max(1, Int((width * Double(rep.pixelsHigh) / Double(rep.pixelsWide)).rounded()))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return image }
        bitmap.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: w, height: h))
        out.addRepresentation(bitmap)
        return out
    }

    private static func save(_ image: NSImage, to url: URL, type: UTType) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: Tool definitions

    static let toolList: [AgentTool] = {
        func tool(_ name: String, _ description: String, _ schema: [String: Any]) -> AgentTool {
            AgentTool(serverID: ComputerControl.serverID, serverName: "Mac", name: name, qualifiedName: "mac__" + name,
                      description: description, inputSchema: HTTP.jsonData(schema), readOnly: name != "convert")
        }
        let path: [String: Any] = ["type": "string", "description": "A path like ~/Downloads/report.pdf (or desktop, documents, downloads)."]
        return [
            tool("info", "This Mac's specs right now: model, chip, cores, RAM, macOS version, storage total and free, battery, displays, uptime. Instant.", [
                "type": "object", "properties": [:] as [String: Any],
            ]),
            tool("apps", "Which apps are running (and in front) or installed. Instant.", [
                "type": "object",
                "properties": ["which": ["type": "string", "enum": ["running", "installed", "all"]],
                               "query": ["type": "string", "description": "Only apps whose name contains this."]],
            ]),
            tool("files", "The user's files, without opening Finder: list a folder (newest first), find files by name (Spotlight), read a file's text (text, code, PDF, Word, RTF, HTML), get a file's info, or reveal it in Finder.", [
                "type": "object",
                "properties": ["action": ["type": "string", "enum": ["list", "find", "read", "info", "reveal"]], "path": path,
                               "query": ["type": "string", "description": "find: part of the file name."]],
                "required": ["action"],
            ]),
            tool("convert", "Convert files, saving new files next to the originals (never overwrites): pdf_to_text, merge_pdfs, images_to_pdf, pdf_to_images, resize_image (width), convert_image (format png/jpg/heic/tiff/gif).", [
                "type": "object",
                "properties": ["action": ["type": "string", "enum": ["pdf_to_text", "merge_pdfs", "images_to_pdf", "pdf_to_images", "resize_image", "convert_image"]],
                               "inputs": ["type": "array", "items": path, "description": "Input file paths, in order."],
                               "format": ["type": "string"], "width": ["type": "number"],
                               "name": ["type": "string", "description": "Name for the new file (merge / images_to_pdf)."]],
                "required": ["action", "inputs"],
            ]),
        ]
    }()
}
