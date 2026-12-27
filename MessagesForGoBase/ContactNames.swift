import Contacts
import Foundation

/// Turns phone numbers and email addresses in Messages into names, on this Mac only.
enum ContactNames {
    static var isAllowed: Bool { CNContactStore.authorizationStatus(for: .contacts) == .authorized }
    static var wasAsked: Bool { CNContactStore.authorizationStatus(for: .contacts) != .notDetermined }

    static func request() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    /// Phone keys (`addPhone`) and lowercased emails → name; nil when Contacts couldn't be read (not allowed, or an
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
            for phone in contact.phoneNumbers { addPhone(phone.value.stringValue, name, to: &names) }
            for email in contact.emailAddresses { names[(email.value as String).lowercased()] = name }
            }
        } catch {
            return nil
        }
        return names
    }

    // MARK: Phone numbers

    /// Regions whose numbers are +1 and ten digits (the North American Numbering Plan).
    private static let plusOneRegions: Set<String> = [
        "US", "CA", "AG", "AI", "AS", "BB", "BM", "BS", "DM", "DO", "GD", "GU", "JM", "KN", "KY", "LC", "MP", "MS",
        "PR", "SX", "TC", "TT", "VC", "VG", "VI"]
    static var homeIsPlusOne: Bool { plusOneRegions.contains(Locale.current.region?.identifier ?? "") }

    /// A phone number as written: with its country code ("+15550100100"), or without one, as only its digits with no
    /// leading zeros. On a Mac set to a +1 region, a ten-digit number there is a +1 number.
    enum Phone: Equatable {
        case international(String)
        case local(String)
    }

    static func phone(_ s: String, plusOne: Bool) -> Phone? {
        let written = s.replacingOccurrences(of: "(0)", with: "")  // "+44 (0)20 …": the 0 is only for calls at home
        var digits = written.compactMap(\.wholeNumberValue).map(String.init).joined()
        guard !digits.isEmpty else { return nil }
        if !written.contains("+") {
            if digits.hasPrefix("00") {
                digits = String(digits.dropFirst(2))
            } else if plusOne, digits.hasPrefix("011") {
                digits = String(digits.dropFirst(3))
            } else if plusOne, digits.count == 10, let first = digits.first, first >= "2" {
                digits = "1" + digits
            } else if !(plusOne && digits.count == 11 && digits.hasPrefix("1")) {
                return .local(withoutZeros(digits))
            }
        }
        // Mexico and Argentina: mobile numbers are written both with and without an extra digit after the country code.
        for (extra, code) in [("521", "52"), ("549", "54")] where digits.count == 13 && digits.hasPrefix(extra) {
            digits = code + digits.dropFirst(3)
        }
        return .international("+" + digits)
    }

    /// Adds a contact's phone number. A second key, its last ten digits, is only for a sender whose number comes without
    /// a country code.
    static func addPhone(_ number: String, _ name: String, to names: inout [String: String], plusOne: Bool = homeIsPlusOne) {
        switch phone(number, plusOne: plusOne) {
        case .international(let key): names[key] = name
        case .local(let key): names[key] = name
        case nil: return
        }
        let digits = number.compactMap(\.wholeNumberValue).map(String.init).joined()
        if digits.count >= 7 { names[endKey(digits)] = name }
    }

    /// The contact's name, or the handle itself. Two numbers with country codes match only when they are the same; a
    /// contact saved without one matches the same number in any country.
    static func displayName(_ handle: String, _ names: [String: String], plusOne: Bool = homeIsPlusOne) -> String {
        if handle.contains("@") { return names[handle.lowercased()] ?? handle }
        switch phone(handle, plusOne: plusOne) {
        case .international(let key):
            if let name = names[key] { return name }
            for codeLength in 0...3 {
                let local = withoutZeros(String(key.dropFirst(1 + codeLength)))
                if local.count >= 7, let name = names[local] { return name }
            }
        case .local(let key):
            if let name = names[key] { return name }
            if key.count >= 7, let name = names[endKey(key)] { return name }
        case nil: break
        }
        return handle
    }

    private static func endKey(_ digits: String) -> String { "…" + withoutZeros(String(digits.suffix(10))) }
    private static func withoutZeros(_ digits: String) -> String { String(digits.drop { $0 == "0" }) }
}
