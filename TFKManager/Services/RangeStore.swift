import Foundation
import TFKManagerCore

struct StoredRange: Codable {
    var start: String
    var end: String
}

/// DHCP address ranges per network label, stored per appliance origin. Ranges are configuration,
/// not secrets, so user defaults is enough. Remote mode never reads or writes this store.
enum RangeStore {
    static func load(origin: URL) -> [String: AddressRange] {
        guard let data = UserDefaults.standard.data(forKey: key(origin)),
              let stored = try? JSONDecoder().decode([String: StoredRange].self, from: data) else {
            return [:]
        }
        var ranges: [String: AddressRange] = [:]
        for (label, value) in stored {
            guard let range = AddressRange(start: value.start, end: value.end) else { continue }
            ranges[label] = range
        }
        return ranges
    }

    static func save(_ ranges: [String: AddressRange], origin: URL) {
        var stored: [String: StoredRange] = [:]
        for (label, range) in ranges {
            stored[label] = StoredRange(start: range.start.description, end: range.end.description)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: key(origin))
    }

    private static func key(_ origin: URL) -> String {
        "ranges.\(origin.absoluteString)"
    }
}

/// Manual network assignment per appliance origin; nothing stored means automatic detection.
enum NetworkChoiceStore {
    static func load(origin: URL) -> [LeaseNetwork: String]? {
        guard let stored = UserDefaults.standard.dictionary(forKey: key(origin)) as? [String: String] else {
            return nil
        }
        var choice: [LeaseNetwork: String] = [:]
        for (label, iface) in stored {
            if let network = LeaseNetwork(rawValue: label) { choice[network] = iface }
        }
        return choice
    }

    static func save(_ choice: [LeaseNetwork: String]?, origin: URL) {
        guard let choice else {
            UserDefaults.standard.removeObject(forKey: key(origin))
            return
        }
        let stored = Dictionary(uniqueKeysWithValues: choice.map { ($0.key.rawValue, $0.value) })
        UserDefaults.standard.set(stored, forKey: key(origin))
    }

    private static func key(_ origin: URL) -> String {
        "networks.\(origin.absoluteString)"
    }
}
