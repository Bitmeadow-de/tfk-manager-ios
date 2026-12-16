import Foundation
import TFKManagerCore

struct StoredRange: Codable {
    var start: String
    var end: String
}

/// DHCP address ranges per network, stored per appliance origin. Ranges are configuration, not
/// secrets, so user defaults is enough.
enum RangeStore {
    static func load(origin: URL) -> [LeaseNetwork: AddressRange] {
        guard let data = UserDefaults.standard.data(forKey: key(origin)),
              let stored = try? JSONDecoder().decode([String: StoredRange].self, from: data) else {
            return [:]
        }
        var ranges: [LeaseNetwork: AddressRange] = [:]
        for (label, value) in stored {
            guard let network = LeaseNetwork(rawValue: label),
                  let range = AddressRange(start: value.start, end: value.end) else { continue }
            ranges[network] = range
        }
        return ranges
    }

    static func save(_ ranges: [LeaseNetwork: AddressRange], origin: URL) {
        var stored: [String: StoredRange] = [:]
        for (network, range) in ranges {
            stored[network.rawValue] = StoredRange(start: range.start.description, end: range.end.description)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: key(origin))
    }

    private static func key(_ origin: URL) -> String {
        "ranges.\(origin.absoluteString)"
    }
}
