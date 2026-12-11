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
