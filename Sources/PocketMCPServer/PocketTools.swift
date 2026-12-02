import AppKit
import PDFKit
import PocketCore

/// Pocket's tools for AI assistants. Each wraps the same code the app's windows use.
public enum PocketTools {
    public static var all: [Tool] {
        [beautify, removeBackground, compress, zip, convert, pdfMerge, pdfSplit, pdfMakeSearchable, pdfText,
         recognizeText, searchScreenshots, cleanLinks, convertColor, convertTime, macCheck]
    }

    // MARK: Pictures

    static let beautify = Tool(
        name: "beautify",
        title: "Beautify a screenshot",
        description: """
        Puts a screenshot or picture on a backdrop with padding, rounded corners and a soft shadow, ready to share, and \
        saves it as a new PNG next to the original (name-beautified.png). Window captures (⇧⌘4 then Space) keep their \
        own corners and shadow. Returns the new file's path and a small preview.
        """,
        properties: [
            "path": ["type": "string", "description": "The screenshot or picture (absolute path)."],
            "backdrop": ["type": "string", "enum": BeautifyStyle.Backdrop.allCases.map(\.rawValue),
                         "description": "What's behind it. midnight (default) dawn ocean forest sunset are glows; random draws orbs from `seed`; blur is the picture itself blurred; light, dark, or clear (transparent)."],
            "padding": ["type": "string", "enum": BeautifyStyle.Padding.allCases.map(\.rawValue), "description": "Room around it (default medium)."],
            "size": ["type": "string", "enum": BeautifyStyle.Size.allCases.map(\.rawValue),
                     "description": "fit (default) wraps the picture; wide is 16:9, standard 4:3, square 1:1."],
            "corners": ["type": "string", "enum": BeautifyStyle.Corners.allCases.map(\.rawValue), "description": "How round the corners are (default small)."],
            "shadow": ["type": "boolean", "description": "A soft shadow under it (default true)."],
            "seed": ["type": "integer", "minimum": 1, "description": "For backdrop random: the same seed draws the same backdrop. Left out, a new one is drawn."],
            "output": ["type": "string", "description": "Where to save the PNG instead (must not exist yet)."],
            "preview": ["type": "boolean", "description": "Include a small preview image in the result (default true)."],
        ],
        required: ["path"],
        readOnly: false
    ) { arguments in
        let url = try arguments.file("path")
        guard let image = ScreenshotReadingImage.load(url) else { throw ToolError("\(url.lastPathComponent) isn't a picture Pocket can open.") }
        var style = BeautifyStyle()
        style.backdrop = try arguments.choice("backdrop", BeautifyStyle.Backdrop.self) ?? style.backdrop
        style.padding = try arguments.choice("padding", BeautifyStyle.Padding.self) ?? style.padding
        style.size = try arguments.choice("size", BeautifyStyle.Size.self) ?? style.size
        style.corners = try arguments.choice("corners", BeautifyStyle.Corners.self) ?? style.corners
        style.shadow = arguments.bool("shadow") ?? true
        style.seed = arguments.int("seed").map { UInt64(max(1, $0)) } ?? UInt64.random(in: 1...UInt64(Int.max))
        guard let result = Beautifier.render(image, style: style) else { throw ToolError("Couldn't make the picture.") }
        let destination = try arguments.destination(FileNaming.unique(
            url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-beautified.png")))
        try PNG.write(result, to: destination)
        var data: [String: Any] = ["output": destination.path, "width": result.width, "height": result.height,
                                   "backdrop": style.backdrop.rawValue, "padding": style.padding.rawValue, "size": style.size.rawValue,
                                   "corners": style.corners.rawValue, "shadow": style.shadow]
        if style.backdrop == .random { data["seed"] = Int(clamping: style.seed) }
        return .data(data, images: arguments.bool("preview") == false ? [] : PNG.preview(result))
    }

    static let removeBackground = Tool(
        name: "remove_background",
        title: "Remove a picture's background",
        description: """
        Cuts the subject (people, pets, objects) out of a picture with macOS's own subject lifting, or takes away a plain \
        background (a logo or signature on paper), and saves a transparent PNG next to it (name-cutout.png).
        """,
        properties: [
            "path": ["type": "string", "description": "The picture (absolute path)."],
            "crop": ["type": "boolean", "description": "Crop to the subject (default false)."],
            "output": ["type": "string", "description": "Where to save the PNG instead (must not exist yet)."],
            "preview": ["type": "boolean", "description": "Include a small preview image in the result (default true)."],
        ],
        required: ["path"],
        readOnly: false
    ) { arguments in
        let url = try arguments.file("path")
        let result = try BackgroundRemover.remove(fromFile: url, crop: arguments.bool("crop") ?? false)
        let destination = try arguments.destination(FileNaming.unique(
            url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-cutout.png")))
        try PNG.write(result.image, to: destination)
        return .data(["output": destination.path, "width": result.image.width, "height": result.image.height,
                      "method": result.method == .subject ? "subject found by macOS" : "plain background taken away"],
                     images: arguments.bool("preview") == false ? [] : PNG.preview(result.image))
    }

    static let convert = Tool(
        name: "convert",
        title: "Convert a file",
        description: """
        Converts pictures (png jpg heic tiff avif gif bmp ico pdf), a PDF's first page to a picture, and, with FFmpeg \
        installed, video and sound (mp4 mov m4v mkv webm gif avi mp3 m4a wav flac aac ogg opus). The new file goes next \
        to the original. Other kinds of file need the Convert window in Pocket.
        """,
        properties: [
            "path": ["type": "string", "description": "The file to convert (absolute path)."],
            "to": ["type": "string", "description": "The new file's extension, such as png, jpg, heic, mp4 or mp3."],
        ],
        required: ["path", "to"],
        readOnly: false
    ) { arguments in
        let url = try arguments.file("path")
        let target = try arguments.requiredString("to")
        guard let output = try NativeConverter.convert(url, to: target, in: url.deletingLastPathComponent(), ffmpeg: Tools.ffmpeg) else {
            throw ToolError("This conversion needs Pocket's Convert window (or FFmpeg, for video and sound).")
        }
        return .data(["output": output.path, "bytes": Compressor.size(of: output)])
    }

    static let recognizeText = Tool(
        name: "recognize_text",
        title: "Read the text in a picture",
        description: "Reads the text in a picture or screenshot on the Mac (Vision, many languages), line by line, top to bottom.",
        properties: ["path": ["type": "string", "description": "The picture (absolute path)."]],
        required: ["path"],
        readOnly: true
    ) { arguments in
        let url = try arguments.file("path")
        let lines = try ScreenshotReading.recognizeText(at: url)
        let text = lines.map(\.text).joined(separator: "\n")
        return ToolOutput(text: text.isEmpty ? "No text found." : text, structured: ["lines": lines.map(\.text)])
    }

    // MARK: Files

    static let compress = Tool(
        name: "compress",
        title: "Compress files",
        description: """
        Makes smaller copies of photos (JPEG, HEIC, PNG), PDFs, videos and sound, next to each original \
        (name-compressed.ext). A copy that wouldn't be smaller isn't kept. Videos can take a while.
        """,
        properties: [
            "paths": ["type": "array", "items": ["type": "string"], "description": "Files to compress (absolute paths)."],
            "level": ["type": "string", "enum": CompressionLevel.allCases.map(\.rawValue),
                      "description": "balanced (default): much smaller, looks the same; smallest; best: smaller, barely touched."],
        ],
        required: ["paths"],
        readOnly: false
    ) { arguments in
        let urls = try arguments.files("paths")
        let level = try arguments.choice("level", CompressionLevel.self) ?? .balanced
        var results: [[String: Any]] = []
        for url in urls {
            do {
                let result = try await Compressor.compress(url, level: level)
                var row: [String: Any] = ["source": url.path, "before": result.before, "after": result.after,
                                          "percentSmaller": result.percentSmaller]
                if let output = result.output { row["output"] = output.path }
                if let note = result.note { row["note"] = note }
                results.append(row)
            } catch {
                results.append(["source": url.path, "error": error.localizedDescription])
            }
        }
        return .data(["results": results])
    }

    static let zip = Tool(
        name: "zip",
        title: "Zip files",
        description: "Puts files or folders into one .zip next to the first, as Finder's Compress does.",
        properties: ["paths": ["type": "array", "items": ["type": "string"], "description": "Files or folders (absolute paths)."]],
        required: ["paths"],
        readOnly: false
    ) { arguments in
        let urls = try arguments.files("paths")
        let result = try Compressor.zip(urls)
        return .data(["output": result.output?.path ?? "", "before": result.before, "after": result.after])
    }

    // MARK: PDF

    /// The documents, opening pictures as pages.
    static func documents(_ urls: [URL]) throws -> [PDFDocument] {
        try urls.map { url in
            if url.pathExtension.lowercased() == "pdf" {
                guard let document = PDFDocument(url: url) else { throw ToolError("\(url.lastPathComponent) isn't a PDF Pocket can open.") }
                guard !document.isLocked else { throw ToolError("\(url.lastPathComponent) needs a password to open.") }
                return document
            }
            guard let document = PDFStudio.document(fromImage: url) else { throw ToolError("\(url.lastPathComponent) isn't a PDF or picture.") }
            return document
        }
    }

    static func pages(_ documents: [PDFDocument]) -> [PageRef] {
        documents.enumerated().flatMap { source, document in (0..<document.pageCount).map { PageRef(source: source, index: $0) } }
    }

    static let pdfMerge = Tool(
        name: "pdf_merge",
        title: "Merge PDFs",
        description: "Joins PDFs and pictures (as pages) into one new PDF, in the order given. The files given aren't changed.",
        properties: [
            "paths": ["type": "array", "items": ["type": "string"], "description": "PDFs and pictures, in order (absolute paths)."],
            "output": ["type": "string", "description": "Where to save it (default: next to the first, “name merged.pdf”)."],
        ],
        required: ["paths"],
        readOnly: false
    ) { arguments in
        let urls = try arguments.files("paths")
        let sources = try documents(urls)
        let all = pages(sources)
        let first = urls[0]
        let destination = try arguments.destination(FileNaming.unique(
            first.deletingLastPathComponent().appendingPathComponent(first.deletingPathExtension().lastPathComponent + " merged.pdf")))
        try PDFStudio.data(all, from: sources, options: PDFSaveOptions()).write(to: destination, options: .withoutOverwriting)
        return .data(["output": destination.path, "pages": all.count])
    }

    static let pdfSplit = Tool(
        name: "pdf_split",
        title: "Split a PDF",
        description: "Splits a PDF into several, every N pages or by page ranges such as “1-3, 5, 8-”, next to the original (“name 1.pdf”, “name 2.pdf”…).",
        properties: [
            "path": ["type": "string", "description": "The PDF (absolute path)."],
            "every": ["type": "integer", "minimum": 1, "description": "Pages per file."],
            "ranges": ["type": "string", "description": "Page ranges, one file each: “1-3, 5, 8-”."],
        ],
        required: ["path"],
        readOnly: false
    ) { arguments in
        let url = try arguments.file("path")
        let sources = try documents([url])
        let all = pages(sources)
        let groups: [[PageRef]]
        if let ranges = arguments.string("ranges") {
            guard let parsed = PDFStudio.ranges(ranges, in: all) else { throw ToolError("Couldn't read the ranges “\(ranges)”.") }
            groups = parsed
        } else if let every = arguments.int("every"), every > 0 {
            groups = PDFStudio.chunks(all, every: every)
        } else {
            throw ToolError("Give “every” (pages per file) or “ranges”.")
        }
        let written = try PDFStudio.split(groups, from: sources, name: url.deletingPathExtension().lastPathComponent,
                                          into: url.deletingLastPathComponent())
        return .data(["outputs": written.map(\.path)])
    }

    static let pdfMakeSearchable = Tool(
        name: "pdf_make_searchable",
        title: "Make a scanned PDF's text selectable",
        description: """
        Reads the text on scanned pages (Vision, many languages) and lays it over them invisibly, so it can be selected, \
        copied and searched while the pages look the same. Saves a new PDF (name-searchable.pdf). The first run after \
        installing can take a little longer.
        """,
        properties: [
            "path": ["type": "string", "description": "The PDF (absolute path)."],
            "output": ["type": "string", "description": "Where to save it instead (must not exist yet)."],
        ],
        required: ["path"],
        readOnly: false
    ) { arguments in
        let url = try arguments.file("path")
        let document = try documents([url])[0]
        let made = try PDFStudio.makeSearchable(document)
        let destination = try arguments.destination(FileNaming.unique(
            url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-searchable.pdf")))
        guard let data = made.document.dataRepresentation() else { throw ToolError("Couldn't save the PDF.") }
        try data.write(to: destination, options: .withoutOverwriting)
        return .data(["output": destination.path, "pages": made.document.pageCount, "pagesRead": made.recognized])
    }

    static let pdfText = Tool(
        name: "pdf_text",
        title: "Get a PDF's text",
        description: "The text of a PDF, page by page. Scanned pages have none: use pdf_make_searchable first.",
        properties: [
            "path": ["type": "string", "description": "The PDF (absolute path)."],
            "max_characters": ["type": "integer", "minimum": 1, "description": "Stop after this many characters (default 100000)."],
        ],
        required: ["path"],
        readOnly: true
    ) { arguments in
        let url = try arguments.file("path")
        let sources = try documents([url])
        var text = PDFStudio.text(pages(sources), from: sources)
        let limit = arguments.int("max_characters") ?? 100_000
        let cut = text.count > limit
        if cut { text = String(text.prefix(limit)) + "\n\n[…cut at \(limit) characters]" }
        let scanned = (0..<sources[0].pageCount).filter { sources[0].page(at: $0).map(PDFStudio.isScanned) ?? false }.count
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ToolOutput(text: "No text in this PDF\(scanned > 0 ? ": \(scanned) page(s) are scans; use pdf_make_searchable" : "").",
                              structured: ["text": "", "scannedPages": scanned])
        }
        return ToolOutput(text: text, structured: ["text": text, "pages": sources[0].pageCount, "scannedPages": scanned, "cut": cut])
    }

    // MARK: Screenshots

    static let searchScreenshots = Tool(
        name: "search_screenshots",
        title: "Search screenshots",
        description: """
        Finds screenshots by the words in them, what they show or their names, using Pocket's Screenshots index \
        (accents optional). Newest first. Needs Screenshots turned on in Pocket.
        """,
        properties: [
            "query": ["type": "string", "description": "Words to look for; every word must match."],
            "limit": ["type": "integer", "minimum": 1, "description": "At most this many (default 10)."],
        ],
        required: ["query"],
        readOnly: true
    ) { arguments in
        let query = try arguments.requiredString("query")
        guard FileManager.default.fileExists(atPath: ScreenshotIndex.defaultURL.path) else {
            throw ToolError("Pocket's Screenshots isn't turned on yet, so there's nothing to search.")
        }
        let index = try ScreenshotIndex()
        let found = Array(index.search(query).prefix(arguments.int("limit") ?? 10))
        let formatter = ISO8601DateFormatter()
        let rows: [[String: Any]] = found.map { entry in
            ["path": entry.path, "name": entry.suggestedName ?? entry.fileName, "captured": formatter.string(from: entry.captured),
             "description": entry.caption, "text": String(entry.text.prefix(400)), "exists": FileManager.default.fileExists(atPath: entry.path)]
        }
        return .data(["count": rows.count, "screenshots": rows])
    }

    // MARK: Text, colours, time

    static let cleanLinks = Tool(
        name: "clean_links",
        title: "Clean tracking out of links",
        description: "Takes tracking (utm_ tags, fbclid, gclid, share codes) out of links and unwraps redirect links, in a link or in text with links. Everything else stays exactly as it was.",
        properties: ["text": ["type": "string", "description": "A link, or text containing links."]],
        required: ["text"],
        readOnly: true
    ) { arguments in
        let text = try arguments.requiredString("text")
        let cleaned = LinkCleanup.cleanText(text)
        return ToolOutput(text: cleaned ?? text, structured: ["text": cleaned ?? text, "changed": cleaned != nil])
    }

    static let convertColor = Tool(
        name: "convert_color",
        title: "Convert a colour",
        description: "Reads a colour (#hex, rgb(), hsl(), oklch()) and gives it in every format, with its contrast on white and black.",
        properties: ["color": ["type": "string", "description": "Such as #0A84FF, rgb(10 132 255) or hsl(210 100% 52%)."]],
        required: ["color"],
        readOnly: true
    ) { arguments in
        let raw = try arguments.requiredString("color")
        guard let color = ColorValue.parse(raw) else { throw ToolError("“\(raw)” isn't a colour Pocket can read.") }
        let white = ColorValue(r: 1, g: 1, b: 1), black = ColorValue(r: 0, g: 0, b: 0)
        return .data(["hex": color.hex, "rgb": color.rgb, "hsl": color.hsl, "oklch": color.oklch, "swiftUI": color.swiftUI,
                      "contrastOnWhite": (color.contrast(with: white) * 100).rounded() / 100,
                      "contrastOnBlack": (color.contrast(with: black) * 100).rounded() / 100])
    }

    static let convertTime = Tool(
        name: "convert_time",
        title: "Convert a time between time zones",
        description: """
        A time in your cities (those saved in Pocket's Time Zones, or here, London, New York and Tokyo): “now”, “3pm \
        tokyo”, “tomorrow 9:30 in New York”. Places by city, nickname or abbreviation (SF, PST, CET, JST).
        """,
        properties: [
            "text": ["type": "string", "description": "A time and place, or empty for now."],
            "cities": ["type": "array", "items": ["type": "string"], "description": "Places to show instead of the saved ones."],
        ],
        required: [],
        readOnly: true
    ) { arguments in
        let query = ZoneLookup.parse(arguments.string("text") ?? "")
        let here = TimeZone.current
        let moment = query.hour == nil && query.city == nil ? Date() : ZoneLookup.moment(query, here: here)
        var cities: [ZoneCity]
        if let names = arguments.values["cities"] as? [String], !names.isEmpty {
            cities = try names.map { name in
                guard let city = ZoneLookup.city(named: name) ?? ZoneLookup.search(name, limit: 1).first else {
                    throw ToolError("Pocket doesn't know a place called “\(name)”.")
                }
                return city
            }
        } else {
            cities = savedCities()
        }
        if let city = query.city, !cities.contains(where: { $0.zone == city.zone }) { cities.append(city) }
        let rows: [[String: Any]] = cities.map { city in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.timeZone = city.timeZone
            formatter.dateFormat = "HH:mm, EEE d MMM"
            return ["city": city.name, "zone": city.zone, "time": formatter.string(from: moment),
                    "offsetFromHere": ZoneLookup.offset(of: city.timeZone, from: here, at: moment),
                    "here": city.zone == here.identifier]
        }
        if !query.rest.trimmingCharacters(in: .whitespaces).isEmpty, query.city == nil, query.hour == nil {
            throw ToolError("Couldn't read “\(query.rest)” as a time or place.")
        }
        return .data(["moment": ISO8601DateFormatter().string(from: moment), "cities": rows])
    }

    /// The cities saved in Pocket's Time Zones window, or its starting set.
    static func savedCities() -> [ZoneCity] {
        if let data = UserDefaults(suiteName: "lv.edvards.Pocket")?.data(forKey: "timeZoneCities"),
           let saved = try? JSONDecoder().decode([ZoneCity].self, from: data), !saved.isEmpty {
            return saved
        }
        let zone = TimeZone.current.identifier
        let here = ZoneCity(name: zone.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone, zone: zone)
        let others = [ZoneCity(name: "London", zone: "Europe/London"), ZoneCity(name: "New York", zone: "America/New_York"),
                      ZoneCity(name: "Tokyo", zone: "Asia/Tokyo")]
        return [here] + others.filter { $0.zone != zone }
    }

    // MARK: Mac Check

    static let macCheck = Tool(
        name: "mac_check",
        title: "Check why the Mac is slow or hot",
        description: """
        Watches every running program for a few seconds, then says in one sentence why the Mac is hot, slow or noisy, \
        with the busiest apps, heat, memory, battery and free disk space. Only reads; never quits anything.
        """,
        properties: ["seconds": ["type": "integer", "minimum": 1, "maximum": 10, "description": "How long to watch (default 3)."]],
        required: [],
        readOnly: true
    ) { arguments in
        let seconds = Double(min(10, max(1, arguments.int("seconds") ?? 3)))
        let first = try MacCheck.sampleProcesses()
        let started = Date()
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let second = try MacCheck.sampleProcesses()
        let culprits = MacCheck.culprits(before: first, after: second, seconds: Date().timeIntervalSince(started),
                                         excluding: [ProcessInfo.processInfo.processIdentifier])
        let snapshot = MacCheck.Snapshot(culprits: culprits, thermal: MacCheck.Thermal(ProcessInfo.processInfo.thermalState),
                                         memory: MacCheck.readMemory(), battery: MacCheck.readBattery(), disk: MacCheck.readDisk(),
                                         coreCount: ProcessInfo.processInfo.activeProcessorCount)
        let verdict = MacCheck.verdict(for: snapshot)
        let gb = { (bytes: Int64) in (Double(bytes) / 1_000_000_000 * 10).rounded() / 10 }
        var data: [String: Any] = [
            "verdict": verdict.headline, "detail": verdict.detail,
            "busiest": snapshot.topCulprits.map { culprit -> [String: Any] in
                var row: [String: Any] = ["name": culprit.name, "cores": (culprit.cores * 10).rounded() / 10,
                                          "memoryGB": gb(culprit.memoryBytes), "processes": culprit.processCount]
                if let explanation = culprit.explanation { row["explanation"] = explanation }
                return row
            },
            "memory": ["usedGB": gb(snapshot.memory.usedBytes), "totalGB": gb(snapshot.memory.totalBytes),
                       "swapGB": gb(snapshot.memory.swapUsedBytes)],
        ]
        if let disk = snapshot.disk { data["disk"] = ["freeGB": gb(disk.availableBytes), "totalGB": gb(disk.totalBytes)] }
        if let battery = snapshot.battery {
            var row: [String: Any] = ["percent": battery.percent, "charging": battery.charging]
            if let health = battery.healthPercent { row["healthPercent"] = health }
            if let cycles = battery.cycleCount { row["cycles"] = cycles }
            data["battery"] = row
        }
        return .data(data)
    }
}

/// Opening pictures the way the app does (orientation applied, any format macOS reads).
enum ScreenshotReadingImage {
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

enum PNG {
    static func data(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let data = data(image) else { throw ToolError("Couldn't make the PNG.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .withoutOverwriting)
    }

    /// A small copy for the assistant to look at.
    static func preview(_ image: CGImage) -> [Data] {
        data(Beautifier.scaled(image, longest: 640)).map { [$0] } ?? []
    }
}
