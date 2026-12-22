import SwiftUI

/// Lizenztexte aller mitgelieferten und nachgeladenen Bausteine, auch ohne Internetverbindung lesbar.
struct LicensesView: View {
    private struct License: Identifiable, Hashable {
        let name: String
        let text: String
        var id: String { name }
    }

    @State private var selection: License.ID?

    private let licenses: [License] = (Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? [])
        .compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return License(name: url.deletingPathExtension().lastPathComponent, text: text)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    var body: some View {
        NavigationSplitView {
            List(licenses, selection: $selection) { Text($0.name) }
                .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            if let license = licenses.first(where: { $0.id == selection }) {
                ScrollView {
                    Text(license.text).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.large)
                }
                .id(license.id)
            } else {
                ContentUnavailableView("Lizenz auswählen", systemImage: "doc.text")
            }
        }
        .onAppear { selection = selection ?? licenses.first?.id }
    }
}
