import SwiftUI
import TFKManagerCore

/// Manual choice of the interface behind each network, for routers whose names are not recognised.
struct NetworkAssignmentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var choice: [LeaseNetwork: String] = [:]
    @State private var loaded = false

    private var used: [String] {
        choice.values.filter { !$0.isEmpty }
    }

    private var isDistinct: Bool {
        Set(used).count == used.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(LeaseNetwork.allCases, id: \.self) { network in
                        Picker(network.rawValue, selection: binding(network)) {
                            Text("Nicht vorhanden").tag("")
                            ForEach(options(for: network)) { interface in
                                Text(verbatim: interface.label).tag(interface.iface)
                            }
                        }
                    }
                } header: {
                    Text("Welche Schnittstelle des TFK Routers gehört zu welchem Netz?")
                        .textCase(nil)
                } footer: {
                    if !isDistinct {
                        Text("Jede Schnittstelle kann nur einem Netz zugeordnet werden.")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Button("Automatisch erkennen") { save(nil) }
                }
            }
            .pickerStyle(.navigationLink)
            .navigationTitle("Netze zuordnen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Zuordnung bestätigen") { save(choice.filter { !$0.value.isEmpty }) }
                        .disabled(!isDistinct || used.isEmpty)
                }
            }
            .onAppear {
                guard !loaded else { return }
                choice = model.routerNetworks?.ifaces ?? [:]
                loaded = true
            }
        }
    }

    /// The router's interfaces, plus the current value if the router did not list it.
    private func options(for network: LeaseNetwork) -> [RouterInterface] {
        let interfaces = model.routerNetworks?.interfaces ?? []
        guard let current = choice[network], !current.isEmpty,
              !interfaces.contains(where: { $0.iface == current }) else { return interfaces }
        return interfaces + [RouterInterface(iface: current)]
    }

    private func binding(_ network: LeaseNetwork) -> Binding<String> {
        Binding(
            get: { choice[network] ?? "" },
            set: { choice[network] = $0 }
        )
    }

    private func save(_ choice: [LeaseNetwork: String]?) {
        dismiss()
        Task { await model.chooseNetworks(choice) }
    }
}
