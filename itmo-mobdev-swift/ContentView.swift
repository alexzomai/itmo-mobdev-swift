import SwiftUI

extension APIError {
    var title: LocalizedStringKey {
        switch self {
        case .credentials: "credentials"
        case .expired: "expired"
        case .network: "network"
        case .server: "server"
        case .storage: "storage"
        }
    }
}

struct ContentView: View {
    @Bindable var model: ChatModel
    @State private var landscape = false

    var body: some View {
        Group {
            if model.account == nil {
                LoginView(model: model)
            } else if landscape {
                HStack(spacing: 0) {
                    NavigationStack { channels }
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.34 }
                    Divider()
                    NavigationStack {
                        if let name = model.selected, let room = model.rooms[name] {
                            MessagesView(model: model, room: room)
                                .id(name)
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button("closeChat", systemImage: "chevron.left") { model.selected = nil }
                                    }
                                }
                        } else {
                            ContentUnavailableView("choose", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                }
            } else {
                NavigationStack {
                    channels
                        .navigationDestination(item: $model.selected) { name in
                            if let room = model.rooms[name] {
                                MessagesView(model: model, room: room)
                            }
                        }
                }
            }
        }
        .background {
            Color.clear
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width > proxy.size.height
                } action: { landscape = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .onChange(of: model.account, initial: true) {
            if model.account != nil { Task { await model.loadChannels() } }
        }
        .fullScreenCover(item: $model.photo) { photo in
            ImageView(model: model, photo: photo)
        }
    }

    private var channels: some View {
        List(model.channels, id: \.self) { name in
            Button {
                model.open(name)
            } label: {
                HStack {
                    Text(name).foregroundStyle(.primary)
                    Spacer()
                    if model.selected == name {
                        Image(systemName: "checkmark")
                    } else if !landscape {
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .listRowBackground(model.selected == name ? Color.accentColor.opacity(0.15) : Color.clear)
        }
        .listStyle(.plain)
        .navigationTitle("channels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("logout", systemImage: "rectangle.portrait.and.arrow.right") { model.logout() }
        }
        .refreshable { await model.loadChannels() }
        .overlay {
            if model.channels.isEmpty && model.error == nil {
                if model.loading {
                    ProgressView("loading")
                } else {
                    ContentUnavailableView("noChannels", systemImage: "bubble.left")
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if let error = model.error {
                RetryView(error: error) { Task { await model.loadChannels() } }
            }
        }
    }
}

struct LoginView: View {
    let model: ChatModel
    @State private var name = ""
    @State private var password = ""
    @State private var showPassword = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("signIn").font(.largeTitle.bold())
                TextField("login", text: $name)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Group {
                        if showPassword {
                            TextField("password", text: $password)
                        } else {
                            SecureField("password", text: $password)
                        }
                    }
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(showPassword ? LocalizedStringKey("hidePassword") : "showPassword")
                }
                .onChange(of: name) { model.loginError = nil }
                .onChange(of: password) { model.loginError = nil }
                if let error = model.loginError {
                    Text(error.title).foregroundStyle(.red)
                }
                if model.signingIn {
                    ProgressView("loading")
                } else {
                    Button("signIn") {
                        showPassword = false
                        Task { await model.login(name, password: password) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.isEmpty || password.isEmpty)
                }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 420)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}

struct RetryView: View {
    let error: APIError
    let retry: () -> Void

    var body: some View {
        VStack {
            Text(error.title).foregroundStyle(.red)
            Button("retry", action: retry)
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding(8)
    }
}
