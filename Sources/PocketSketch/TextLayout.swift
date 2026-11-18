import AppKit

/// Builds and measures the attributed text for text shapes, notes and labels.
///
/// Formatting the user applied (bold, italic, underline, strikethrough) is kept
/// per character; the font family, size and colour always come from the shape's
/// style, so changing the style restyles the whole text.
public enum TextLayout {
    public enum Role { case text, label, arrowLabel, note }

    public static let labelPadding: CGFloat = 16
    public static let notePadding: CGFloat = 16
    public static let textPadding: CGFloat = 4
    public static let arrowLabelPadding: CGFloat = 4.25

    public static func fontSize(_ shape: Shape, role: Role) -> CGFloat {
        let size = shape.style.size
        let base: CGFloat = switch role {
        case .text: size.fontSize
        case .label, .note: size.labelFontSize
        case .arrowLabel: size.arrowLabelFontSize
        }
        return base * (shape.scale ?? 1)
    }

    public static func role(for shape: Shape) -> Role {
        switch shape.kind {
        case .text: .text
        case .note: .note
        case .arrow: .arrowLabel
        default: .label
        }
    }

    /// The text with formatting, restyled for the shape. Empty when the shape has no text.
    public static func attributed(_ shape: Shape, theme: SketchTheme, color: CGColor? = nil) -> NSAttributedString {
        let role = role(for: shape)
        let size = fontSize(shape, role: role)
        let base = SketchFonts.font(shape.style.font, size: size)
        let textColor = color ?? (shape.kind == .note ? theme.noteText : theme.solid(shape.style.color))

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch shape.style.align {
        case .start: .left
        case .middle: .center
        case .end: .right
        }
        // Shapes and notes centre their labels unless asked otherwise; free text follows the style.
        if role == .arrowLabel { paragraph.alignment = .center }
        paragraph.lineHeightMultiple = SketchFonts.lineHeight

        let source: NSAttributedString
        if let rich = shape.richText,
           let decoded = try? NSAttributedString(data: rich, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            source = decoded
        } else {
            source = NSAttributedString(string: shape.text ?? "")
        }

        let result = NSMutableAttributedString(string: source.string)
        let whole = NSRange(location: 0, length: result.length)
        result.addAttributes([
            .font: base,
            .foregroundColor: theme.nsColor(textColor),
            .paragraphStyle: paragraph,
        ], range: whole)

        // Carry over only the formatting the user chose.
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attributes, range, _ in
            if let font = attributes[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                let bold = traits.contains(.bold)
                let italic = traits.contains(.italic)
                if bold || italic {
                    result.addAttribute(.font, value: SketchFonts.font(shape.style.font, size: size, bold: bold, italic: italic), range: range)
                }
            }
            if let underline = attributes[.underlineStyle] as? Int, underline != 0 {
                result.addAttribute(.underlineStyle, value: underline, range: range)
            }
            if let strike = attributes[.strikethroughStyle] as? Int, strike != 0 {
                result.addAttribute(.strikethroughStyle, value: strike, range: range)
            }
        }
        return result
    }

    /// Size of the laid-out text, optionally wrapped to `width`.
    public static func measure(_ text: NSAttributedString, width: CGFloat? = nil) -> CGSize {
        guard text.length > 0 else {
            let font = text.length == 0 ? NSFont.systemFont(ofSize: 18) : (text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 18))
            return CGSize(width: 0, height: ceil(font.pointSize * SketchFonts.lineHeight))
        }
        let constraint = CGSize(width: width ?? 100_000, height: 100_000)
        // A trailing newline adds an empty line that boundingRect ignores.
        let measured = text.string.hasSuffix("\n")
            ? NSAttributedString(attributedString: text).appending(" ")
            : text
        let rect = measured.boundingRect(with: constraint, options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    /// The frame size a text shape needs (auto-sized shapes grow; fixed ones wrap).
    public static func textShapeSize(_ shape: Shape, theme: SketchTheme = .light) -> CGSize {
        let text = attributed(shape, theme: theme)
        let padding = textPadding * 2
        if shape.autoSize ?? true {
            let size = measure(text)
            return CGSize(width: max(size.width + padding, fontSize(shape, role: .text) * 0.5), height: size.height + padding)
        }
        let size = measure(text, width: max(1, shape.width - padding))
        return CGSize(width: shape.width, height: size.height + padding)
    }

    /// Notes grow taller to fit their text (never shorter than they are wide).
    public static func noteHeight(_ shape: Shape, theme: SketchTheme = .light) -> CGFloat {
        let text = attributed(shape, theme: theme)
        let size = measure(text, width: max(1, shape.width - notePadding * 2))
        return max(shape.width, size.height + notePadding * 2)
    }
}

private extension NSAttributedString {
    func appending(_ string: String) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: self)
        let attributes = length > 0 ? attributes(at: length - 1, effectiveRange: nil) : [:]
        copy.append(NSAttributedString(string: string, attributes: attributes))
        return copy
    }
}
