import SwiftUI
import TFKManagerCore

struct ConversionView: View {
    let source: Lease

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var network: LeaseNetwork
    @State private var name: String
    @State private var ip: String
    @State private var mac: String
    @State private var snapshot: ReservationSnapshot?
    @State private var confirmsWrite = false

    init(source: Lease) {
        self.source = source
        let network = LeaseNetwork(rawValue: source.network) ?? .green
        _network = State(initialValue: network)
        _name = State(initialValue: source.hostname)
        _ip = State(initialValue: source.ip)
        _mac = State(initialValue: source.mac)
    }

    private var draft: ReservationDraft {
        ReservationDraft(network: network.rawValue, name: name, ip: ip, mac: mac)
    }

    private var review: ReservationReview? {
        snapshot.map { ReservationPreparation.review(draft, snapshot: $0) }
    }

    private var change: ReservationChange? {
        guard let snapshot else { return nil }
        return try? ReservationPreparation.prepare(draft: draft, action: .add, snapshot: snapshot)
    }

    private var canSave: Bool {
        change != nil && !model.isWriting && snapshot != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Netz", selection: $network) {
                        ForEach(LeaseNetwork.allCases) { network in
                            Text(network.rawValue).tag(network)
                        }
                    }
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("IP", text: $ip)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("MAC", text: $mac)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Statische Reservierung")
                } footer: {
                    Text("Die Reservierung wird direkt auf der Firewall angelegt und gilt sofort.")
                }

                if let review, review.hasConflict {
                    Section {
                        if review.exists != nil {
                            Label("Diese Reservierung existiert bereits.", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        if let owner = review.ipOwner {
                            conflictRow(
                                title: String(localized: "IP bereits vergeben"),
                                owner: owner,
                                suggestion: review.freeIP.map { String(localized: "Freie IP übernehmen: ") + $0.description }
                            ) {
                                if let free = review.freeIP { ip = free.description }
                            }
                        }
                        if let owner = review.nameOwner {
                            conflictRow(
                                title: String(localized: "Name bereits vergeben"),
                                owner: owner,
                                suggestion: review.freeName.map { String(localized: "Vorschlag übernehmen: ") + $0 }
                            ) {
                                if let free = review.freeName { name = free }
                            }
                        }
                        if let owner = review.macOwner {
                            conflictRow(
                                title: String(localized: "MAC gehört zu einem anderen Gerät"),
                                owner: owner,
                                suggestion: nil,
                                adopt: nil
                            )
                        }
                    } header: {
                        Text("Konflikte")
                    } footer: {
                        Text("Erst nach dem Beheben der Konflikte lässt sich die Reservierung anlegen.")
                    }
                }

                if let message = model.writeError {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if snapshot == nil {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Bestand wird geladen…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Reservierung anlegen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.isWriting ? String(localized: "Wird gespeichert…") : String(localized: "Anlegen")) {
                        confirmsWrite = true
                    }
                    .disabled(!canSave)
                }
            }
            .confirmationDialog(
                String(localized: "Reservierung auf der Firewall anlegen?"),
                isPresented: $confirmsWrite,
                titleVisibility: .visible
            ) {
                Button("Anlegen") {
                    Task { await save() }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                if let change {
                    Text(verbatim: "\(change.lease.hostname) · \(change.lease.ip) · \(change.lease.mac) · \(network.rawValue)")
                }
            }
            .task {
                if snapshot == nil {
                    snapshot = await model.conversionSnapshot()
                }
            }
            .onAppear { model.beginReview() }
            .onDisappear { model.endReview() }
        }
    }

    @ViewBuilder
    private func conflictRow(
        title: String,
        owner: Lease,
        suggestion: String?,
        adopt: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(verbatim: "\(owner.hostname.isEmpty ? String(localized: "Ohne Namen") : owner.hostname) · \(owner.ip) · \(owner.mac)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.orange)

            if let suggestion, let adopt {
                Button(suggestion, action: adopt)
                    .font(.footnote)
            }
        }
        .padding(.vertical, 2)
    }

    private func save() async {
        guard let change else { return }
        let saved = await model.applyReservation(change)
        if saved {
            dismiss()
        }
    }
}
