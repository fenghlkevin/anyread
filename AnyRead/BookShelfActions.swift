import Observation
import SwiftUI

extension View {
    func confirmBookRemoval(_ selected: Binding<Book?>, library: Library) -> some View {
        alert("删除图书？", isPresented: Binding(
            get: { selected.wrappedValue != nil },
            set: { if !$0 { selected.wrappedValue = nil } }
        ), presenting: selected.wrappedValue) { book in
            Button("取消", role: .cancel) {}
            Button("删除图书", role: .destructive) { library.removeBook(book) }
        } message: { book in
            Text(library.canExportToICloudDrive
                 ? "「\(book.title)」会从已同步的书架删除，并清除本机下载。重新导入原文件可恢复。"
                 : "「\(book.title)」会从书架删除，并清除本机副本。请保留原文件以便重新导入。")
        }
    }
}

@Observable
final class BookTitleEdit {
    let book: Book
    var title: String
    var error: String?

    init(_ book: Book) {
        self.book = book
        title = book.title
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSave: Bool { !trimmedTitle.isEmpty && trimmedTitle != book.title }
}

struct InlineBookTitleEditor: View {
    @Bindable var edit: BookTitleEdit
    let library: Library
    let onFinish: () -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("书名", text: $edit.title)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit(save)
                .accessibilityIdentifier("inlineBookTitle")
            if let error = edit.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer(minLength: 0)
                Button("取消", role: .cancel, action: onFinish)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!edit.canSave)
            }
            .controlSize(.small)
        }
        .onChange(of: edit.title) { _, _ in edit.error = nil }
        .task {
            await Task.yield()
            if !Task.isCancelled { nameFocused = true }
        }
        #if os(macOS)
        .onExitCommand(perform: onFinish)
        #endif
    }

    private func save() {
        guard !edit.trimmedTitle.isEmpty else { return }
        do {
            if edit.canSave { try library.renameBook(edit.book, to: edit.trimmedTitle) }
            onFinish()
        } catch {
            edit.error = error.localizedDescription
        }
    }
}
