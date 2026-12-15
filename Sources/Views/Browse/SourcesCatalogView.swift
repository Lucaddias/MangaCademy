import SwiftUI

/// Catálogo próprio das fontes integradas no roteador, com camada, estado de saúde e domínio ativo.
public struct SourcesCatalogView: View {
    @State private var router = SourceRouter.shared
    @State private var searchText = ""
    @State private var language: LanguageFilter = .portuguese
    @State private var filter: SourceCatalogFilter = .all

    @State private var editingDefinition: SourceDefinition?
    @State private var domainInput = ""
    @State private var invalidDomainAlert = false

    public init() {}

    private var filteredSources: [SourceDefinition] {
        _ = router.healthBySource
        _ = router.domainOverrides
        return router.filterDefinitions(
            query: searchText,
            language: language,
            filter: filter
        )
    }

    public var body: some View {
        let items = filteredSources
        List {
            Section {
                Picker("Idioma", selection: diagnosticBinding($language, "sources_catalog_language")) {
                    ForEach(LanguageFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .diagnosticControl("sources_catalog_language")
                .pickerStyle(.segmented)

                Picker("Filtro", selection: diagnosticBinding($filter, "sources_catalog_filter")) {
                    ForEach(SourceCatalogFilter.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .diagnosticControl("sources_catalog_filter")
                .pickerStyle(.segmented)
            } footer: {
                Text("\(items.count) fontes exibidas · \(router.nativeSourceCount) nativas · \(router.totalSourceCount) ativas no roteador")
            }

            Section {
                ForEach(items) { def in
                    NavigationLink(value: SourceRoute(id: def.id)) {
                        SourceCatalogRow(
                            definition: def,
                            status: router.status(for: def.id),
                            health: router.health(for: def.id),
                            activeUrl: router.activeBaseUrl(for: def.id) ?? def.normalizedBaseUrl,
                            hasOverride: router.domainOverrides[def.id] != nil
                        )
                    }
                    .contextMenu {
                        Button("Testar conexão", systemImage: "antenna.radiowaves.left.and.right") {
                            Task { await router.probeHealth(sourceId: def.id) }
                        }
                        Button("Alterar domínio…", systemImage: "link") {
                            domainInput = router.activeBaseUrl(for: def.id) ?? def.normalizedBaseUrl
                            editingDefinition = def
                        }
                        if router.domainOverrides[def.id] != nil {
                            Button("Restaurar domínio padrão", systemImage: "arrow.uturn.backward") {
                                router.setBaseUrlOverride(nil, for: def.id)
                            }
                        }
                        let snap = router.health(for: def.id)
                        if router.status(for: def.id).isUnavailable || snap.consecutiveFailures > 0 {
                            Button("Limpar estado de falha", systemImage: "arrow.clockwise") {
                                router.resetHealth(for: def.id)
                            }
                        }
                    }
                }
            }
        }
        .themedList()
        .navigationTitle("Catálogo de fontes")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .searchable(text: $searchText, prompt: "Buscar fonte, domínio ou motor...")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Verificar fontes nativas", systemImage: "antenna.radiowaves.left.and.right") {
                        Task { await router.probeNativeSources() }
                    }
                    if router.unhealthySourceCount > 0 {
                        Button("Limpar falhas temporárias", systemImage: "arrow.clockwise") {
                            router.resetAllHealth()
                        }
                    }
                } label: {
                    if router.isProbing {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .refreshable {
            await router.probeNativeSources()
        }
        .alert(
            editingDefinition.map { "Domínio de \($0.name)" } ?? "Domínio da fonte",
            isPresented: Binding(get: { editingDefinition != nil }, set: { if !$0 { editingDefinition = nil } })
        ) {
            TextField("https://exemplo.com", text: $domainInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Salvar") {
                guard let def = editingDefinition else { return }
                if !router.setBaseUrlOverride(domainInput, for: def.id) {
                    invalidDomainAlert = true
                }
                editingDefinition = nil
            }
            if let def = editingDefinition, router.domainOverrides[def.id] != nil {
                Button("Restaurar padrão") {
                    router.setBaseUrlOverride(nil, for: def.id)
                    editingDefinition = nil
                }
            }
            Button("Cancelar", role: .cancel) {
                editingDefinition = nil
            }
        } message: {
            Text("Informe a URL base completa (http:// ou https://) para usar um espelho ou domínio novo.")
        }
        .alert("Domínio inválido", isPresented: $invalidDomainAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Use uma URL válida começando com http:// ou https://.")
        }
        .diagnosticScreen("sources_catalog")
    }
}

private struct SourceCatalogRow: View {
    let definition: SourceDefinition
    let status: SourceStatus
    let health: SourceHealthSnapshot
    let activeUrl: String
    let hasOverride: Bool

    private var hostText: String {
        URL(string: activeUrl)?.host ?? activeUrl
    }

    private var statusBadge: (label: String, color: Color) {
        switch status {
        case .healthy:
            return ("Estável", Theme.positive)
        case .unknown:
            return (definition.tier == .native ? "Nativa" : "Ativa", Theme.accent)
        case .degraded(let failures):
            return ("Instável (\(failures))", Theme.caution)
        case .blocked:
            return ("Cloudflare", Theme.caution)
        case .circuitOpen:
            return ("Em pausa", Theme.critical)
        }
    }

    private var tierBadgeText: String {
        switch definition.tier {
        case .native: return "Nativa"
        case .platform: return "API"
        case .theme: return definition.engine.type
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(definition.name)
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)

                Spacer()

                BadgeView(statusBadge.label, color: statusBadge.color)
            }

            HStack(spacing: 6) {
                BadgeView(LanguageCode.shortLabel(definition.normalizedLanguage), color: Theme.inkSecondary)
                BadgeView(tierBadgeText, color: definition.tier == .native ? Theme.positive : Theme.inkSecondary)
                if hasOverride {
                    BadgeView("Domínio próprio", color: Theme.accent)
                }
                if let latency = health.lastLatencyMs, status == .healthy {
                    Text("\(latency) ms")
                        .font(.caption2)
                        .foregroundStyle(Theme.inkTertiary)
                        .monospacedDigit()
                }
                Spacer()
                Text(hostText)
                    .font(.caption2)
                    .foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1)
            }

            if let error = health.lastError, status != .healthy && status != .unknown {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(Theme.critical)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}
