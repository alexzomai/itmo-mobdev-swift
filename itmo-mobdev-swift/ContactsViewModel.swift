import Combine
import Contacts
import Foundation

nonisolated struct Contact: Identifiable {
    let id: String
    let name: String
    let phones: [String]
    let emails: [String]
    let company: String
    let job: String

    init(_ contact: CNContact) {
        id = contact.identifier
        company = contact.organizationName
        job = contact.jobTitle
        name = CNContactFormatter.string(from: contact, style: .fullName)
            ?? (company.isEmpty ? String(localized: "noName") : company)
        phones = contact.phoneNumbers.map { $0.value.stringValue }
        emails = contact.emailAddresses.map { $0.value as String }
    }
}

class ContactsViewModel: ObservableObject {
    enum State {
        case idle, loading, denied, failed, ready
    }

    @Published var state = State.idle
    @Published var search = ""
    @Published var ascending = true
    private var contacts: [Contact]
    private(set) var access: CNAuthorizationStatus?
    private var contactsChanged = false

    init(contacts: [Contact] = []) {
        self.contacts = Self.sortedByName(contacts)
    }

    nonisolated private static func sortedByName(_ contacts: [Contact]) -> [Contact] {
        contacts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var results: [Contact] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = query.isEmpty ? contacts : contacts.filter { $0.name.localizedStandardContains(query) }
        return ascending ? found : Array(found.reversed())
    }

    #if os(iOS)
    func storeDidChange(isActive: Bool) async {
        guard state == .ready else { return }
        contactsChanged = true
        if isActive { await load() }
    }

    func load() async {
        guard state != .loading else { return }
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if state == .ready && access == status && !contactsChanged { return }

        contactsChanged = false
        state = .loading
        contacts = []

        do {
            if status == .notDetermined {
                _ = try await CNContactStore().requestAccess(for: .contacts)
            }
            access = CNContactStore.authorizationStatus(for: .contacts)
            guard access == .authorized || access == .limited else {
                state = .denied
                return
            }
            contacts = try await readContacts()
            state = .ready
        } catch {
            let status = CNContactStore.authorizationStatus(for: .contacts)
            state = status == .denied || status == .restricted ? .denied : .failed
        }
    }

    @concurrent private func readContacts() async throws -> [Contact] {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var contacts: [Contact] = []
        try CNContactStore().enumerateContacts(with: request) { contact, _ in
            contacts.append(Contact(contact))
        }
        return Self.sortedByName(contacts)
    }
    #endif
}
