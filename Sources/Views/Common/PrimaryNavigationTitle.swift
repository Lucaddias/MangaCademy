import SwiftUI

struct PrimaryNavigationTitle: ToolbarContent {
    let title: LocalizedStringKey

    var body: some ToolbarContent {
        let item = ToolbarItem(placement: .topBarLeading) { TitleLabel(title: title) }
        if #available(iOS 26, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private struct TitleLabel: View {
        let title: LocalizedStringKey

        var body: some View {
            Text(title)
                .modifier(Typography())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityAddTraits(.isHeader)
        }
    }

    struct Typography: ViewModifier {
        @ScaledMetric(relativeTo: .largeTitle) private var pointSize = 32.0

        func body(content: Content) -> some View {
            content
                .font(.system(size: pointSize, weight: .bold))
                .foregroundStyle(Theme.ink)
        }
    }
}
