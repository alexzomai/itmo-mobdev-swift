import Contacts
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: ContactsViewModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                switch viewModel.state {
                case .idle, .loading:
                    ProgressView("loading")
                case .denied:
                    ContentUnavailableView {
                        Label("noAccess", systemImage: "lock")
                    } actions: {
                        settingsButton
                    }
                case .failed:
                    ContentUnavailableView {
                        Label("readError", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("retry") {
                            Task { await viewModel.load() }
                        }
                    }
                case .ready:
                    contactList
                }
            }
            .navigationTitle("contacts")
        }
    }

    private var settingsButton: some View {
        Button("settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
    }

    private var contactList: some View {
        let contacts = viewModel.results
        return List {
            Section {
                ForEach(contacts) { contact in
                    NavigationLink {
                        ContactDetails(contact: contact)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(contact.name)
                                if let phone = contact.phones.first {
                                    Text(phone).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !contact.emails.isEmpty {
                                Image(systemName: "envelope").accessibilityLabel("email")
                            }
                        }
                    }
                }
            } header: {
                Text("found \(contacts.count)")
            }
        }
        .overlay {
            if contacts.isEmpty {
                if viewModel.search.isEmpty {
                    ContentUnavailableView("empty", systemImage: "person.crop.circle")
                } else {
                    ContentUnavailableView("noResults", systemImage: "magnifyingglass")
                }
            }
        }
        .searchable(text: $viewModel.search, prompt: "search")
        .toolbar {
            Button {
                viewModel.ascending.toggle()
            } label: {
                Text(viewModel.ascending ? LocalizedStringKey("ascending") : "descending")
            }
            if viewModel.access == .limited {
                settingsButton
            }
        }
    }
}

struct ContactDetails: View {
    let contact: Contact

    var body: some View {
        List {
            Text(contact.name).font(.title2)
            if !contact.phones.isEmpty {
                Section("phones") {
                    ForEach(contact.phones.indices, id: \.self) { Text(contact.phones[$0]) }
                }
            }
            if !contact.emails.isEmpty {
                Section("email") {
                    ForEach(contact.emails.indices, id: \.self) { Text(contact.emails[$0]) }
                }
            }
            if !contact.company.isEmpty {
                LabeledContent("company", value: contact.company)
            }
            if !contact.job.isEmpty {
                LabeledContent("job", value: contact.job)
            }
        }
        .textSelection(.enabled)
        .navigationTitle("contact")
        .navigationBarTitleDisplayMode(.inline)
    }
}
