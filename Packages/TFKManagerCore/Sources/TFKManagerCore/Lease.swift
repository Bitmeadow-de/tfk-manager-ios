import Foundation

public enum LeaseKind: String, CaseIterable, Hashable, Sendable {
    case staticReservation = "Static reservation"
    case dynamic = "Dynamic lease"
}

public struct Lease: Hashable, Identifiable, Sendable {
    public let network: String
    public let ip: String
    public let mac: String
    public let hostname: String
    public let kind: LeaseKind
    public let isOnline: Bool?
    public let status: String

    public var id: String {
        "\(kind.rawValue)|\(network)|\(ip)|\(mac)"
    }

    public init(
        network: String,
        ip: String,
        mac: String,
        hostname: String,
        kind: LeaseKind,
        isOnline: Bool? = nil,
        status: String = ""
    ) {
        self.network = network
        self.ip = ip
        self.mac = mac
        self.hostname = hostname
        self.kind = kind
        self.isOnline = isOnline
        self.status = status
    }
}

public enum LeaseNetwork: String, CaseIterable, Identifiable, Sendable {
    case green = "Grünes Netz"
    case byod = "BYOD"
    case peripherals = "Peripherie"

    public var id: String { rawValue }

    fileprivate var aliases: [String] {
        switch self {
        case .green: ["lan", "gruen", "grünes netz"]
        case .byod: ["opt4", "wlanbyod", "byod"]
        case .peripherals: ["opt10", "peripherie"]
        }
    }

    static func label(for interface: String) -> String {
        let folded = interface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.first(where: { $0.aliases.contains(folded) })?.rawValue ?? interface
    }
}
