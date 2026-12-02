import SwiftUI

/// Searches the template library and returns the one picked.
struct TemplatePicker: View {
    private static let columns = [GridItem(.adaptive(minimum: AppTheme.TemplatesPanel.pickerTileMinWidth), spacing: AppTheme.Spacing.md)]
    /// Shows only templates of this orientation when set.
    var isPortrait: Bool?
    let onPick: (MotionTemplate) -> Void
    private let catalog = MotionTemplateCatalog.shared
    @State private var query = String()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            TextField(L10n.string("Search templates"), text: $query)
                .textFieldStyle(.roundedBorder)
            if let library = catalog.library {
                let templates = library.templates.filter { template in
                    template.matches(query) && isPortrait.map { $0 == template.isPortrait } != false
                }
                if templates.isEmpty {
                    Text(L10n.string("No templates found."))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                            ForEach(templates) { template in
                                Button { onPick(template) } label: {
                                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                        TemplateThumbnail(template: template, library: library)
                                        Text(verbatim: template.name)
                                            .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.medium))
                                            .foregroundStyle(AppTheme.Text.primaryColor)
                                            .lineLimit(1)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(Text(verbatim: template.description))
                            }
                        }
                    }
                }
            } else if catalog.loadFailed {
                Text(L10n.string("Templates could not be loaded."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Status.errorColor)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(width: AppTheme.TemplatesPanel.pickerSize.width, height: AppTheme.TemplatesPanel.pickerSize.height)
        .task { await catalog.loadForDisplay() }
    }
}
