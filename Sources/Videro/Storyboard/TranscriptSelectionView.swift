import AppKit
import SwiftUI

/// The transcript as read-only text where any selection snaps to whole words.
struct TranscriptSelectionView: NSViewRepresentable {
    let words: [StoryboardWord]
    /// Word index ranges drawn as marked passages.
    let marked: [ClosedRange<Int>]
    /// Puts a blank line's worth of space between transcript lines.
    var spacesLines = false
    @Binding var selection: ClosedRange<Int>?

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: AppTheme.Spacing.md, height: AppTheme.Spacing.md)
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel(L10n.string("Transcript"))
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let textView = scrollView.documentView as! NSTextView
        let coordinator = context.coordinator
        coordinator.selection = $selection
        if coordinator.words != words {
            coordinator.words = words
            let layout = TranscriptText(words: words)
            coordinator.wordRanges = layout.wordRanges
            coordinator.isApplyingSelection = true
            textView.textStorage?.setAttributedString(NSAttributedString(string: layout.string, attributes: [
                .font: NSFont.systemFont(ofSize: AppTheme.FontSize.md),
                .foregroundColor: NSColor.labelColor,
            ]))
            coordinator.isApplyingSelection = false
            coordinator.marked = nil
            coordinator.spacesLines = nil
        }
        if coordinator.spacesLines != spacesLines, let storage = textView.textStorage {
            coordinator.spacesLines = spacesLines
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = AppTheme.Spacing.xs
            paragraph.paragraphSpacing = spacesLines ? AppTheme.Spacing.lg : AppTheme.Spacing.zero
            storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
        }
        if coordinator.marked != marked, let storage = textView.textStorage {
            coordinator.marked = marked
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            let tint = AppTheme.Accent.brandNSColor.withAlphaComponent(AppTheme.Opacity.strong)
            for range in marked {
                if let chars = coordinator.characters(of: range) { storage.addAttribute(.backgroundColor, value: tint, range: chars) }
            }
        }
        let wanted = selection.flatMap(coordinator.characters(of:)) ?? NSRange(location: textView.selectedRange().location, length: 0)
        if textView.selectedRange() != wanted {
            coordinator.isApplyingSelection = true
            textView.setSelectedRange(wanted)
            coordinator.isApplyingSelection = false
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var selection: Binding<ClosedRange<Int>?>
        var words: [StoryboardWord] = []
        var wordRanges: [NSRange] = []
        var marked: [ClosedRange<Int>]?
        var spacesLines: Bool?
        var isApplyingSelection = false

        init(selection: Binding<ClosedRange<Int>?>) { self.selection = selection }

        func characters(of range: ClosedRange<Int>) -> NSRange? {
            guard range.upperBound < wordRanges.count else { return nil }
            return NSUnionRange(wordRanges[range.lowerBound], wordRanges[range.upperBound])
        }

        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange proposed: NSRange) -> NSRange {
            guard !isApplyingSelection else { return proposed }
            return TranscriptText.words(in: proposed, wordRanges: wordRanges).flatMap(characters(of:)) ?? proposed
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingSelection, let textView = notification.object as? NSTextView else { return }
            let words = TranscriptText.words(in: textView.selectedRange(), wordRanges: wordRanges)
            if selection.wrappedValue != words { selection.wrappedValue = words }
        }
    }
}

/// The transcript's text and where each word sits in it.
struct TranscriptText {
    let string: String
    let wordRanges: [NSRange]

    init(words: [StoryboardWord]) {
        var string = ""
        var ranges: [NSRange] = []
        for word in words {
            if let previous = ranges.last {
                string += Self.endsSentence((string as NSString).substring(with: previous)) ? "\n" : " "
            }
            let start = (string as NSString).length
            string += word.text
            ranges.append(NSRange(location: start, length: (string as NSString).length - start))
        }
        self.string = string
        wordRanges = ranges
    }

    static func endsSentence(_ word: String) -> Bool {
        word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]")).last.map { ".?!…".contains($0) } ?? false
    }

    /// The words a character selection touches; a caret selects the word it sits in or just after.
    static func words(in selection: NSRange, wordRanges: [NSRange]) -> ClosedRange<Int>? {
        if selection.length == 0 {
            let index = wordRanges.firstIndex { $0.location <= selection.location && selection.location <= NSMaxRange($0) }
            return index.map { $0...$0 }
        }
        guard let first = wordRanges.firstIndex(where: { NSMaxRange($0) > selection.location }),
              let last = wordRanges.lastIndex(where: { $0.location < NSMaxRange(selection) }),
              first <= last else { return nil }
        return first...last
    }
}
