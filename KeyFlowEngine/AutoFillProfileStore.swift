import Foundation
import UIKit
import Combine

/// Your contact details for one-tap AutoFill of name, address, phone and email fields.
public struct AutoFillProfile: Codable, Equatable {
    public var givenName: String = ""
    public var familyName: String = ""
    public var phone: String = ""
    public var street1: String = ""
    public var street2: String = ""
    public var city: String = ""
    public var state: String = ""
    public var postalCode: String = ""
    public var country: String = ""
    public var organization: String = ""

    public init() {}

    public var fullName: String {
        [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var fullAddress: String {
        let cityLine = [city, [state, postalCode].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: ", ")
        return [street1, street2, cityLine, country].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    public var isEmpty: Bool { self == AutoFillProfile() }
}

public struct AutoFillSuggestion: Equatable {
    public let label: String
    public let value: String
    public let systemImage: String
}

public final class AutoFillProfileStore: ObservableObject {
    public static let shared = AutoFillProfileStore()

    @Published public var profile: AutoFillProfile {
        didSet { save() }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: KeyFlowConstants.autofillProfileStorageKey),
           let decoded = try? JSONDecoder().decode(AutoFillProfile.self, from: data) {
            profile = decoded
        } else {
            profile = AutoFillProfile()
        }
    }

    public func reload() {
        if let data = defaults.data(forKey: KeyFlowConstants.autofillProfileStorageKey),
           let decoded = try? JSONDecoder().decode(AutoFillProfile.self, from: data),
           decoded != profile {
            profile = decoded
        }
    }

    /// Suggestions for the text field's declared content type (only non-empty values).
    public func suggestions(for contentType: UITextContentType?, keyboardType: UIKeyboardType?) -> [AutoFillSuggestion] {
        let p = profile
        var out: [AutoFillSuggestion] = []
        func add(_ label: String, _ value: String, _ icon: String) {
            if !value.isEmpty { out.append(AutoFillSuggestion(label: label, value: value, systemImage: icon)) }
        }
        switch contentType {
        case .some(.name): add("Name", p.fullName, "person.crop.circle")
        case .some(.givenName): add("First name", p.givenName, "person.crop.circle")
        case .some(.familyName): add("Last name", p.familyName, "person.crop.circle")
        case .some(.telephoneNumber): add("Phone", p.phone, "phone")
        case .some(.fullStreetAddress): add("Address", p.fullAddress, "house")
        case .some(.streetAddressLine1): add("Street", p.street1, "house")
        case .some(.streetAddressLine2): add("Apt / Suite", p.street2, "house")
        case .some(.addressCity): add("City", p.city, "building.2")
        case .some(.addressState): add("State", p.state, "map")
        case .some(.addressCityAndState): add("City", [p.city, p.state].filter { !$0.isEmpty }.joined(separator: ", "), "building.2")
        case .some(.postalCode): add("ZIP", p.postalCode, "mappin.and.ellipse")
        case .some(.countryName): add("Country", p.country, "globe")
        case .some(.organizationName): add("Company", p.organization, "briefcase")
        default:
            if keyboardType == .phonePad { add("Phone", p.phone, "phone") }
        }
        return out
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: KeyFlowConstants.autofillProfileStorageKey)
        }
    }
}
