import SwiftUI

@main struct MyApp: App {
    @State private var model = ChatModel(account: Keychain.read())

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
