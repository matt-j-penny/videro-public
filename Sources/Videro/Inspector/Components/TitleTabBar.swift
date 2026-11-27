import SwiftUI

struct TitleTabBar: View {
    let titleKeys: [String]
    let selected: String?
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xl) {
            ForEach(titleKeys, id: \.self) { key in
                tab(key)
            }
            Spacer(minLength: AppTheme.Spacing.zero)
        }
        .padding(.horizontal, AppTheme.Spacing.lgXl)
        .panelHeaderBar()
    }

    private func tab(_ titleKey: String) -> some View {
        let active = selected == titleKey
        return Button {
            onSelect(titleKey)
        } label: {
            Text(L10n.string(key: titleKey))
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.semibold))
                .lineLimit(1)
                .foregroundStyle(active ? AppTheme.Accent.brand : AppTheme.Text.secondaryColor)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(L10n.string(key: titleKey))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
