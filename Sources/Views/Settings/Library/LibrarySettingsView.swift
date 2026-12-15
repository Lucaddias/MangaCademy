import SwiftUI
import SwiftData

struct LibrarySettingsView: View {
    @State private var librarySettings = LibrarySettings.shared
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @AppStorage("chapter_swipe_start") private var swipeStart = ChapterSwipeAction.toggleBookmark.rawValue
    @AppStorage("chapter_swipe_end") private var swipeEnd = ChapterSwipeAction.toggleRead.rawValue

    var body: some View {
        Form {
            Section {
                NavigationLink("Categorias (\(categories.count))") { CategoryManagerView() }
                NavigationLink("Atualizações") { UpdateSettingsView() }
                Picker("Categoria ao adicionar", selection: diagnosticBinding($librarySettings.defaultCategory, "settings_default_category")) {
                    Text("Padrão").tag("")
                    Text("Perguntar sempre").tag("ask")
                    ForEach(categories) { Text($0.name).tag($0.id) }
                }
                .diagnosticControl("settings_default_category")
                Picker("Deslizar para a direita", selection: diagnosticBinding($swipeStart, "settings_swipe_start")) {
                    ForEach(ChapterSwipeAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .diagnosticControl("settings_swipe_start")
                Picker("Deslizar para a esquerda", selection: diagnosticBinding($swipeEnd, "settings_swipe_end")) {
                    ForEach(ChapterSwipeAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .diagnosticControl("settings_swipe_end")
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Biblioteca")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("settings_library")
    }
}
