import SwiftUI

struct AudioPanelTab: View {
    var body: some View {
        ScrollView {
            SilenceDetectionSection()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.Background.surfaceColor)
    }
}
