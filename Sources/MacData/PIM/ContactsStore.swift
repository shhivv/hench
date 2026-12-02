import Contacts
import Foundation
import HostKit

/// Who to look for. Every given field must match.
public struct ContactQuery: Codable, Hashable, Sendable {
    /// Part of the name, as Contacts matches names.
    public var name: String?
    /// An email address (the whole address).
    public var email: String?
    /// A phone number, in any format.
    public var phone: String?
    public var limit: Int

    public init(name: String? = nil, email: String? = nil, phone: String? = nil, limit: Int = 25) {
        self.name = name; self.email = email; self.phone = phone; self.limit = limit
    }
}

/// A contact, compact: empty fields are left out of the JSON.
public struct ContactInfo: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var organization: String?
    public var jobTitle: String?
    public var emails: [String]
    public var phones: [String]

    enum CodingKeys: String, CodingKey {
        case id, name, organization, emails, phones
        case jobTitle = "job_title"
    }

    /// As a tool result: empty lists left out too.
    public var json: JSONValue {
        var object: [String: JSONValue] = ["id": .string(id), "name": .string(name)]
        if let organization { object["organization"] = .string(organization) }
        if let jobTitle { object["job_title"] = .string(jobTitle) }
        if !emails.isEmpty { object["emails"] = .array(emails.map(JSONValue.string)) }
        if !phones.isEmpty { object["phones"] = .array(phones.map(JSONValue.string)) }
        return .object(object)
    }
}

/// Contacts search. Read-only, and never prompts except in `requestAccess`.
public final class ContactsStore: @unchecked Sendable {
    // Created on first use: a CNContactStore connects to the address book as soon as it exists, and checking
    // arguments or authorization should not.
    private let lock = NSLock()
    private var created: CNContactStore?
    private var store: CNContactStore {
        lock.withLock {
            let store = created ?? CNContactStore()
            created = store
            return store
        }
    }

    public init() {}

    /// The host's access to contacts, without asking.
    public static var authorization: PIMAuthorization { PIMAuthorization(CNContactStore.authorizationStatus(for: .contacts)) }

    /// Asks the user for access to contacts (a system prompt) and returns the result.
    public func requestAccess() async throws -> PIMAuthorization {
        try PIMAuthorization.requireUsageDescription("NSContactsUsageDescription")
        _ = try await store.requestAccess(for: .contacts)
        return Self.authorization
    }

    /// Contacts matching every given field, at most `limit`.
    public func search(_ query: ContactQuery) throws -> [ContactInfo] {
        let name = query.name.flatMap(Self.nonEmpty)
        let email = query.email.flatMap(Self.nonEmpty)
        let phone = query.phone.flatMap(Self.nonEmpty)
        guard name != nil || email != nil || phone != nil else { throw HostError.invalidArguments("search needs a name, email or phone") }
        guard query.limit > 0 else { throw HostError.invalidArguments("limit must be positive") }
        try Self.authorization.requireRead("contacts")

        // The most selective field picks the candidates; the rest are checked on them.
        let predicate: NSPredicate
        if let email { predicate = CNContact.predicateForContacts(matchingEmailAddress: email) }
        else if let phone { predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone)) }
        else { predicate = CNContact.predicateForContacts(matchingName: name!) }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        let contacts: [CNContact]
        do {
            contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        } catch {
            throw HostError(.commandFailed, "Could not search contacts: \(error.localizedDescription)")
        }
        return contacts.lazy.map(Self.info).filter { info in
            if let name, !info.name.localizedCaseInsensitiveContains(name) && !(info.organization ?? "").localizedCaseInsensitiveContains(name) {
                return false
            }
            if let email, !info.emails.contains(where: { $0.caseInsensitiveCompare(email) == .orderedSame }) { return false }
            if let phone, !info.phones.contains(where: { Self.digits($0).hasSuffix(Self.digits(phone).suffix(7)) }) { return false }
            return true
        }.prefix(query.limit).map { $0 }
    }

    static func info(_ contact: CNContact) -> ContactInfo {
        let formatted = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        return ContactInfo(
            id: contact.identifier, name: formatted.isEmpty ? contact.organizationName : formatted,
            organization: nonEmpty(contact.organizationName), jobTitle: nonEmpty(contact.jobTitle),
            emails: contact.emailAddresses.map { $0.value as String }, phones: contact.phoneNumbers.map { $0.value.stringValue }
        )
    }

    static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func digits(_ text: String) -> String { text.filter(\.isNumber) }
}
