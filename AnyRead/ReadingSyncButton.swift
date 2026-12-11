import SwiftUI

struct ReadingSyncButton: View {
    let book: Book
    let library: Library
    @State private var checking = false

    var body: some View {
        let status = library.readingSyncStatus(for: book)
        Button {
            checking = true
            Task {
                await library.syncFromInterface()
                checking = false
            }
        } label: {
            Label(checking ? "正在检查…" : status.text, systemImage: status.icon)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(checking || !library.hasSync)
        .accessibilityLabel("阅读进度 · \(status.text)")
        .accessibilityHint("检查 iCloud 是否收到新的进度")
        #if os(macOS)
        .help("点击检查 iCloud 阅读进度")
        #endif
    }
}
