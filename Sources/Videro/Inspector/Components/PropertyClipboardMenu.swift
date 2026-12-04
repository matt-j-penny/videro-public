import SwiftUI

extension View {
    /// Right-click Copy and Paste for one Properties-panel value.
    func propertyClipboardMenu(clips: [Clip], property: AnimatableProperty) -> some View {
        modifier(PropertyClipboardMenu(clips: clips, property: property))
    }
}

private struct PropertyClipboardMenu: ViewModifier {
    let clips: [Clip]
    let property: AnimatableProperty

    @Environment(EditorViewModel.self) private var editor

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .contextMenu {
                let name = L10n.string(key: property.displayName)
                Button(L10n.string("Copy \(name)")) {
                    if let clip = clips.first { editor.copyProperty(property, from: clip) }
                }
                .disabled(clips.count != 1)
                Button(L10n.string("Paste \(name)")) {
                    editor.pasteProperty(property, to: clips.map(\.id))
                }
                .disabled(editor.propertyPasteTargets(property, in: clips.map(\.id)).isEmpty)
            }
    }
}
