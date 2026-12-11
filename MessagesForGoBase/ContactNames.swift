import Contacts
import Foundation

/// Turns phone numbers and email addresses in Messages into names, on this Mac only.
enum ContactNames {
    static var isAllowed: Bool { CNContactStore.authorizationStatus(for: .contacts) == .authorized }
    static var wasAsked: Bool { CNContactStore.authorizationStatus(for: .contacts) != .notDetermined }

    static func request() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    /// Phone keys (last 10 digits) and lowercased emails → name; nil when Contacts couldn't be read (not allowed, or an
    /// error), so a failed read is never taken for an empty address book.
    static func load() -> [String: String]? {
        guard isAllowed else { return nil }
        let store = CNContactStore()
        var names: [String: String] = [:]
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                    CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        do {
            try store.enumerateContacts(with: request) { contact, _ in
            var name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            if name.isEmpty { name = contact.organizationName }
            guard !name.isEmpty else { return }
            for phone in contact.phoneNumbers { names[phoneKey(phone.value.stringValue)] = name }
            for email in contact.emailAddresses { names[(email.value as String).lowercased()] = name }
            }
        } catch {
            return nil
        }
        return names
    }

    static func phoneKey(_ s: String) -> String {
        String(s.filter(\.isNumber).suffix(10))
    }

    static func displayName(_ handle: String, _ names: [String: String]) -> String {
        if handle.contains("@") { return names[handle.lowercased()] ?? handle }
        let key = phoneKey(handle)
        if !key.isEmpty, let name = names[key] { return name }
        return handle
    }
}
