import AppKit
import SwiftUI

/// A Keychain-backed API key field: shows the stored key masked, saves a pasted one, and removes it.
struct APIKeySettingRow: View {
    let title: String
    let getKeyTitle: String
    let placeholder: String
    let consoleURL: URL
    let load: @Sendable () async -> String
    /// Stores the key, or removes it when nil. A thrown error is shown under the field and nothing is stored.
    let save: @Sendable (String?) async throws -> Void

    @State private var hasKey = false
    @State private var maskedKey = ""
    @State private var draft = ""
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            header
            HStack(spacing: AppTheme.Spacing.sm) {
                field
                trailingControl
            }
            if let failure {
                Text(verbatim: failure)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: refresh)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(verbatim: title)
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                .foregroundStyle(AppTheme.Text.primaryColor)

            Button(action: openConsole) {
                HStack(spacing: AppTheme.Spacing.xxs) {
                    Text(verbatim: getKeyTitle)
                    Image(systemName: "arrow.up.right")
                        .font(.system(
                            size: AppTheme.FontSize.xs,
                            weight: AppTheme.FontWeight.semibold
                        ))
                }
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Accent.link)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .pointerStyle(.link)
        }
    }

    private var field: some View {
        SecureField(hasKey ? maskedKey : placeholder, text: $draft)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .font(.system(size: AppTheme.FontSize.sm, design: .monospaced))
            .foregroundStyle(AppTheme.Text.primaryColor)
            .onSubmit(store)
            .disabled(isSaving)
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.smMd)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(AppTheme.Background.baseColor.opacity(AppTheme.Opacity.medium))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(
                        isFocused ? AppTheme.Border.primaryColor : AppTheme.Border.subtleColor,
                        lineWidth: AppTheme.BorderWidth.thin
                    )
            )
            .animation(.easeOut(duration: AppTheme.Anim.hover), value: isFocused)
    }

    @ViewBuilder
    private var trailingControl: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        if isSaving {
            ProgressView().controlSize(.small)
        } else if !trimmed.isEmpty {
            Button(L10n.string("Save"), action: store)
                .buttonStyle(.capsule(.prominent, size: .regular))
                .controlSize(.large)
        } else if hasKey {
            Button(action: remove) {
                Image(systemName: "trash")
                    .font(.system(size: AppTheme.FontSize.md))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
            }
            .buttonStyle(.capsule(.secondary, size: .regular))
            .controlSize(.large)
            .help(L10n.string("Remove API key"))
        }
    }

    private func openConsole() {
        NSWorkspace.shared.open(consoleURL, configuration: .init(), completionHandler: nil)
    }

    private func refresh() {
        Task { applyKey(await load()) }
    }

    private func store() {
        let key = draft.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !isSaving else { return }
        isFocused = false
        isSaving = true
        failure = nil
        Task {
            do {
                try await save(key)
                draft = ""
                applyKey(key)
            } catch {
                failure = error.localizedDescription
            }
            isSaving = false
        }
    }

    private func remove() {
        draft = ""
        failure = nil
        Task {
            try? await save(nil)
            applyKey("")
        }
    }

    private func applyKey(_ key: String) {
        hasKey = !key.isEmpty
        maskedKey = key.count > 4
            ? String(repeating: "\u{2022}", count: 36) + key.suffix(4)
            : String(repeating: "\u{2022}", count: 32)
    }
}
