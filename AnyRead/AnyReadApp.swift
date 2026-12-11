import SwiftUI

@main
struct AnyReadApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            LibraryWindow(library: library)
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 760)
        #endif
    }
}

private struct LibraryWindow: View {
    let library: Library
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            #if os(macOS)
            MacBookShelf(library: library)
            #else
            MobileBookShelf(library: library)
            #endif
        }
        .task {
            while !Task.isCancelled {
                if scenePhase == .active { await library.synchronize() }
                do { try await Task.sleep(for: .seconds(7)) } catch { break }
            }
        }
        .onChange(of: scenePhase) { _, _ in
            Task { await library.synchronize() }
        }
        .alert(library.driveNotice?.title ?? "iCloud Drive", isPresented: Binding(
            get: { library.driveNotice != nil },
            set: { if !$0 { library.driveNotice = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.driveNotice?.message ?? "")
        }
        .alert("AnyRead", isPresented: Binding(
            get: { library.error != nil },
            set: { if !$0 { library.error = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.error ?? "")
        }
    }
}
