import AVFoundation
import Foundation
import FoundationModels
import ImageIO
import NaturalLanguage
import Vision

/// Reads screenshots on this Mac: text with Vision, names with Apple's on-device model.
public enum ScreenshotReading {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif"]
    public static let videoExtensions: Set<String> = ["mov", "mp4"]

    // MARK: Text

    /// Recognises the text in an image file, or in a frame from the middle of a screen recording.
    /// Latin-script languages (Latvian included, though Vision has no Latvian model) are read with
    /// language detection on; accents it can't read come out without them.
    public static func recognizeText(at url: URL) throws -> [ScreenshotNaming.Line] {
        guard let image = try cgImage(at: url) else { return [] }
        return try recognizeText(in: image)
    }

    public static func recognizeText(in image: CGImage) throws -> [ScreenshotNaming.Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        // Latvian isn't offered; these cover its letters best and keep English first.
        request.recognitionLanguages = ["en-US", "de-DE", "pl-PL", "cs-CZ", "ru-RU"].filter { supported.contains($0) }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let observations = request.results ?? []
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            // Vision's boxes start at the bottom left; flip to top-left.
            let box = observation.boundingBox
            return ScreenshotNaming.Line(text: candidate.string, confidence: Double(candidate.confidence),
                                         box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
        .sorted { abs($0.box.minY - $1.box.minY) > 0.01 ? $0.box.minY < $1.box.minY : $0.box.minX < $1.box.minX }
    }

    /// The picture to read: the image itself, or a still from a recording.
    public static func cgImage(at url: URL) throws -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            let asset = AVURLAsset(url: url)
            let seconds = CMTimeGetSeconds(asset.duration)
            let time = CMTime(seconds: seconds.isFinite && seconds > 0 ? seconds / 2 : 0, preferredTimescale: 600)
            return try generator.copyCGImage(at: time, actualTime: nil)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func pixelSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The text's language, if it can tell ("en", "lv"…).
    public static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }

    // MARK: Names from the on-device model

    /// Whether Apple's on-device model can name text in this language on this Mac.
    public static func modelCanName(language: String?) -> Bool {
        let model = SystemLanguageModel.default
        guard case .available = model.availability, let language else { return false }
        return model.supportedLanguages.contains { $0.languageCode?.identifier == language }
    }

    static let instructions = """
    You name screenshot files. You get the text found in a screenshot, top to bottom. Reply with one \
    file name: 2 to 5 lowercase English words joined by hyphens that say specifically what the \
    screenshot is about. Name the app or site first when it's clear, then the subject: the exact \
    error, the product, the event or the document. Use words from the text. Never use vague words \
    such as details, message, title, info, question, comments, screenshot or page. Examples: \
    xcode-no-such-module-alamofire, docker-port-already-allocated, flight-booking-riga-stockholm, \
    github-add-dark-mode-settings. Reply with the file name only.
    """

    /// A name from Apple's on-device model, or nil if it's unavailable, slow or gives something unusable.
    public static func modelName(for lines: [ScreenshotNaming.Line], timeout: TimeInterval = 8) async -> String? {
        let text = lines.map(\.text).joined(separator: "\n")
        guard text.count >= 12, modelCanName(language: language(of: text)) else { return nil }
        let prompt = "Text in the screenshot, top to bottom:\n" + String(text.prefix(1500))
        let answer: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions)
                return try? await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let answer else { return nil }
        let firstLine = answer.split(whereSeparator: \.isNewline).first.map(String.init) ?? answer
        let name = ScreenshotNaming.slug(firstLine.replacingOccurrences(of: #"\.(png|jpe?g)$"#, with: "", options: .regularExpression))
        guard ScreenshotNaming.isGoodName(name), let name, ScreenshotNaming.isSpecific(name) else { return nil }
        // The model must stay grounded: every real word has to come from the text (allowing other
        // endings, "icon" for "icons"). This drops invented words such as a made-up product name.
        guard ScreenshotNaming.isGrounded(name, in: text) else { return nil }
        return name
    }

    /// The name for a screenshot: the model's, else one from the text, else the date.
    public static func name(for lines: [ScreenshotNaming.Line], captured: Date, useModel: Bool = true) async -> (name: String, source: NameSource) {
        if useModel, let name = await modelName(for: lines) { return (name, .model) }
        if let name = ScreenshotNaming.fallbackName(lines: lines) { return (name, .text) }
        return (ScreenshotNaming.dateName(date: captured), .date)
    }

    public enum NameSource: String, Codable, Sendable {
        case model, text, date
    }
}
