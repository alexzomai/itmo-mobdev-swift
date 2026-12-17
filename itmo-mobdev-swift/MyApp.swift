import Contacts
import SwiftUI

@main struct MyApp: App {
    @StateObject private var viewModel = ContactsViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange)) { _ in
                    Task { await viewModel.storeDidChange(isActive: scenePhase == .active) }
                }
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active {
                Task { await viewModel.load() }
            }
        }
    }
}
