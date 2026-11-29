// Measures text with CoreText the way the Mac app sizes text boxes (TextLayout.measure and TextStyle+AppKit),
// for comparing the Windows measurement against it. Reads [{fontsDir, cases: [...]}] JSON on stdin; prints [[w, h]].
import AppKit
import CoreText

struct Case: Decodable {
    var text: String
    var fontName: String
    var bold: Bool
    var italic: Bool
    var widthScale: Double
    var heightScale: Double
    var size: Double
    var tracking: Double
    var lineSpacing: Double
    var maxWidth: Double?
}

struct Input: Decodable {
    var fontsDir: String
    var cases: [Case]
}

let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
let fontsDir = URL(fileURLWithPath: input.fontsDir)
for family in try FileManager.default.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil) {
    for file in (try? FileManager.default.contentsOfDirectory(at: family, includingPropertiesForKeys: nil)) ?? []
    where ["ttf", "otf"].contains(file.pathExtension.lowercased()) {
        CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
    }
}

func font(_ c: Case) -> NSFont {
    let size = CGFloat(c.size)
    let base = NSFont(name: c.fontName, size: size) ?? NSFont.systemFont(ofSize: size)
    var traits = CTFontGetSymbolicTraits(base as CTFont)
    if c.bold { traits.insert(.traitBold) } else { traits.remove(.traitBold) }
    if c.italic { traits.insert(.traitItalic) } else { traits.remove(.traitItalic) }
    var resolved = base
    if let descriptor = CTFontDescriptorCreateCopyWithSymbolicTraits(CTFontCopyFontDescriptor(base as CTFont), traits, [.traitBold, .traitItalic]) {
        resolved = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
    }
    if c.widthScale != 1 || c.heightScale != 1 {
        var transform = CGAffineTransform(scaleX: CGFloat(c.widthScale), y: CGFloat(c.heightScale))
        resolved = CTFontCreateCopyWithAttributes(resolved as CTFont, size, &transform, nil) as NSFont
    }
    return resolved
}

var sizes: [[Double]] = []
for c in input.cases {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = CGFloat(c.lineSpacing)
    let string = NSMutableAttributedString(string: c.text, attributes: [.font: font(c), .paragraphStyle: paragraph, .kern: c.tracking])
    if c.text.last?.isNewline == true {
        string.append(NSAttributedString(string: "\u{200B}", attributes: [.font: font(c), .paragraphStyle: paragraph, .kern: 0]))
    }
    let framesetter = CTFramesetterCreateWithAttributedString(string)
    let size = CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter, CFRange(location: 0, length: 0), nil,
        CGSize(width: c.maxWidth.map { CGFloat($0) } ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude), nil
    )
    sizes.append([Double(size.width), Double(size.height)])
}
print(String(decoding: try JSONEncoder().encode(sizes), as: UTF8.self))
