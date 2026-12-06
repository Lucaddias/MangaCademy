import SwiftUI

public struct ReaderFloatingBar: View {
    let hasPrevious: Bool
    let hasNext: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onOpenChaptersList: () -> Void
    let onOpenSettings: () -> Void
    let onOpenComments: () -> Void
    let onReportOrReload: () -> Void
    let onScrollToTop: () -> Void
    
    public init(
        hasPrevious: Bool,
        hasNext: Bool,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onOpenChaptersList: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenComments: @escaping () -> Void,
        onReportOrReload: @escaping () -> Void,
        onScrollToTop: @escaping () -> Void
    ) {
        self.hasPrevious = hasPrevious
        self.hasNext = hasNext
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onOpenChaptersList = onOpenChaptersList
        self.onOpenSettings = onOpenSettings
        self.onOpenComments = onOpenComments
        self.onReportOrReload = onReportOrReload
        self.onScrollToTop = onScrollToTop
    }
    
    public var body: some View {
        HStack(spacing: 0) {
            // 1. Previous Chapter (<)
            BarIconButton(
                diagnosticID: "reader_bar_previous",
                systemName: "chevron.left",
                isEnabled: hasPrevious,
                action: onPrevious
            )
            
            // 2. Chapters List Sheet (≡)
            BarIconButton(
                diagnosticID: "reader_bar_chapters",
                systemName: "list.bullet",
                action: onOpenChaptersList
            )
            
            // 3. Settings (⚙)
            BarIconButton(
                diagnosticID: "reader_bar_settings",
                systemName: "gearshape",
                action: onOpenSettings
            )
            
            // 4. Comments / Info (💬)
            BarIconButton(
                diagnosticID: "reader_bar_info",
                systemName: "bubble.left",
                action: onOpenComments
            )
            
            // 5. Warning / Reload (⚠)
            BarIconButton(
                diagnosticID: "reader_bar_reload",
                systemName: "exclamationmark.triangle",
                action: onReportOrReload
            )
            
            // 6. Scroll to Top (↑)
            BarIconButton(
                diagnosticID: "reader_bar_scroll_top",
                systemName: "arrow.up",
                action: onScrollToTop
            )
            
            // 7. Next Chapter (>)
            BarIconButton(
                diagnosticID: "reader_bar_next",
                systemName: "chevron.right",
                isEnabled: hasNext,
                action: onNext
            )
        }
        .frame(height: 52)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.13, green: 0.13, blue: 0.14).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 6)
        )
        .padding(.horizontal, 24)
    }
}

private struct BarIconButton: View {
    let diagnosticID: StaticString
    let systemName: String
    var isEnabled: Bool = true
    let action: () -> Void
    
    var body: some View {
        Button(action: {
            guard isEnabled else { return }
            OperationalDiagnostics.shared.activate(diagnosticID)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(isEnabled ? Color.white.opacity(0.9) : Color.white.opacity(0.25))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .diagnosticControl(diagnosticID)
        .disabled(!isEnabled)
    }
}
