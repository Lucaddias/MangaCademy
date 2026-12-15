import SwiftUI

/// Sugestões que aparecem abaixo da busca a partir da 3ª letra. A primeira é a mais provável e vem destacada.
struct SearchSuggestionList: View {
    let suggestions: [CatalogSuggestion]
    let onSelect: (CatalogSuggestion) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { position, suggestion in
                if position > 0 {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                        .padding(.leading, 44)
                }
                row(suggestion, isTop: position == 0)
            }
        }
        .padding(.vertical, Theme.Space.xs)
        .floatingSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private func row(_ suggestion: CatalogSuggestion, isTop: Bool) -> some View {
        Button {
            onSelect(suggestion)
        } label: {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: isTop ? "sparkle.magnifyingglass" : "magnifyingglass")
                    .font(.subheadline.weight(isTop ? .semibold : .regular))
                    .foregroundStyle(isTop ? Theme.accent : Theme.inkTertiary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                    Text(suggestion.title)
                        .textRole(isTop ? .bodyStrong : .body)
                        .lineLimit(1)
                    Text(detail(for: suggestion, isTop: isTop))
                        .textRole(.caption)
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.Space.s)
                Image(systemName: "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.vertical, Theme.Space.s)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .diagnosticControl("browse_pick_suggestion")
        .accessibilityLabel(accessibilityLabel(for: suggestion, isTop: isTop))
        .accessibilityHint("Busca esta obra em todas as fontes")
    }

    /// "Mais provável · também Kimetsu no Yaiba · PT-BR, EN +3 · 22 fontes"
    private func detail(for suggestion: CatalogSuggestion, isTop: Bool) -> String {
        var parts: [String] = []
        if isTop { parts.append("Mais provável") }
        if let alias = suggestion.alias { parts.append("também \(alias)") }
        if !suggestion.languages.isEmpty { parts.append(languages(suggestion.languages)) }
        parts.append(suggestion.sourceCount == 1 ? "1 fonte" : "\(suggestion.sourceCount) fontes")
        return parts.joined(separator: " · ")
    }

    private func languages(_ codes: [String]) -> String {
        let ordered = codes.sorted { rank($0) < rank($1) }
        let shown = ordered.prefix(2).map { $0.uppercased() }.joined(separator: ", ")
        return ordered.count > 2 ? "\(shown) +\(ordered.count - 2)" : shown
    }

    /// Português e inglês primeiro: são os idiomas que o app prioriza.
    private func rank(_ code: String) -> Int {
        switch LanguageCode.base(code) {
        case "pt": return 0
        case "en": return 1
        default: return 2
        }
    }

    private func accessibilityLabel(for suggestion: CatalogSuggestion, isTop: Bool) -> String {
        var parts = [suggestion.title]
        if isTop { parts.append("mais provável") }
        if let alias = suggestion.alias { parts.append("também conhecido como \(alias)") }
        parts.append(suggestion.sourceCount == 1 ? "1 fonte" : "\(suggestion.sourceCount) fontes")
        return parts.joined(separator: ", ")
    }
}
