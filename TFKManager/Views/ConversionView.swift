import SwiftUI
import TFKManagerCore

private enum RemoteMoveAction: String, Hashable {
    case add
    case update
}

/// What the lease form is opened for.
enum LeaseEditor: Hashable, Identifiable {
    case move(Lease)
    case create(network: String)
    case edit(Lease)

    var id: Self { self }
}

struct ConversionView: View {
    let editor: LeaseEditor

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var network: String
    @State private var name: String
    @State private var ip: String
    @State private var mac: String
    @State private var updateIP = true
    @State private var updateMAC = true

    // Direct mode local review
    @State private var snapshot: ReservationSnapshot?
    @State private var confirmsWrite = false

    // Remote mode server review
    @State private var remoteReport: RemoteMoveReport?
    @State private var remoteIsReviewing = false
    @State private var remoteReviewError: String?
    @State private var remoteApplyError: String?
    @State private var remoteAction: RemoteMoveAction = .add
    @State private var isSaving = false

    // The lease in the way: edited in a sheet on top, so everything entered here stays.
    @State private var blocker: LeaseEditor?
    @State private var deleteTarget: Lease?

    init(editor: LeaseEditor) {
        self.editor = editor
        switch editor {
        case .move(let lease), .edit(let lease):
            _network = State(initialValue: lease.network)
            _name = State(initialValue: lease.hostname)
            _ip = State(initialValue: lease.ip)
            _mac = State(initialValue: lease.mac)
        case .create(let network):
            _network = State(initialValue: network)
            _name = State(initialValue: "")
            _ip = State(initialValue: "")
            _mac = State(initialValue: "")
        }
        if case .edit = editor { _remoteAction = State(initialValue: .update) }
    }

    /// The reservation being edited.
    private var original: Lease? {
        if case .edit(let lease) = editor { return lease }
        return nil
    }

    private var title: String {
        switch editor {
        case .move: L10n.s("Dynamisches Lease in statisch umwandeln")
        case .create: L10n.s("Neues statisches Lease anlegen")
        case .edit: L10n.s("Statisches Lease bearbeiten")
        }
    }

    private var isRemote: Bool { model.isRemoteMode }

    private var draft: ReservationDraft {
        ReservationDraft(network: network, name: name, ip: ip, mac: mac, original: original)
    }

    private var review: ReservationReview? {
        snapshot.map { ReservationPreparation.review(draft, snapshot: $0) }
    }

    private var action: ReservationPreparation.Action {
        original == nil ? .add : .edit
    }

    /// Why the reservation cannot be saved as entered; `nil` when it can.
    private var directProblem: ReservationDraftError? {
        guard let snapshot else { return nil }
        do {
            _ = try ReservationPreparation.prepare(draft: draft, action: action, snapshot: snapshot)
            return nil
        } catch {
            return error as? ReservationDraftError
        }
    }

    private var canSaveDirect: Bool {
        snapshot != nil && directProblem == nil && !model.isWriting
    }

    private var canAddRemote: Bool {
        guard let report = remoteReport else { return false }
        return report.add?.ok == true && report.leaseValid != false
    }

    private var canUpdateRemote: Bool {
        guard let report = remoteReport else { return false }
        return (original != nil || report.targetOnNetwork == true) && report.update?.ok == true
    }

    private var canApplyRemote: Bool {
        guard !remoteIsReviewing, !isSaving else { return false }
        return remoteAction == .update ? canUpdateRemote : canAddRemote
    }

    private var canApply: Bool {
        isRemote ? canApplyRemote : canSaveDirect
    }

    private var remoteReviewKey: String {
        [network, name, ip, mac, updateIP ? "1" : "0", updateMAC ? "1" : "0"].joined(separator: "|")
    }

    private var confirmationTitle: String {
        if original != nil { return title }
        if isRemote {
            return remoteAction == .update ? L10n.s("Statischen Eintrag aktualisieren") : title
        }
        return L10n.s("Reservierung auf dem TFK Router anlegen?")
    }

    private var actionButtonTitle: String {
        if model.isWriting || isSaving { return L10n.s("Wird gespeichert…") }
        if original != nil { return L10n.s("Lease aktualisieren") }
        if isRemote, remoteAction == .update { return L10n.s("Statischen Eintrag aktualisieren") }
        if isRemote, case .move = editor { return L10n.s("Umwandeln…") }
        return L10n.s("Anlegen")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Netz", selection: $network) {
                        ForEach(model.availableNetworks, id: \.self) { label in
                            Text(label).tag(label)
                        }
                    }
                    .disabled(original != nil)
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
                    Text(isRemote
                        ? L10n.s("Die Reservierung wird über IServ auf dem TFK Router gespeichert und gilt sofort.")
                        : L10n.s("Die Reservierung wird direkt auf dem TFK Router gespeichert und gilt sofort."))
                }
                .disabled(isSaving || model.isWriting)

                if isRemote {
                    remoteSections
                } else {
                    directConflictSections
                }

                if let message = isRemote ? remoteApplyError : model.writeError {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if (isRemote && remoteIsReviewing && remoteReport == nil) || (!isRemote && snapshot == nil) {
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
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionButtonTitle) {
                        confirmsWrite = true
                    }
                    .disabled(!canApply)
                }
            }
            .confirmationDialog(
                confirmationTitle,
                isPresented: $confirmsWrite,
                titleVisibility: .visible
            ) {
                Button(actionButtonTitle) {
                    if isRemote {
                        Task { await applyRemote() }
                    } else {
                        Task { await saveDirect() }
                    }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text(verbatim: "\(name) · \(ip) · \(mac) · \(network)")
            }
            .sheet(item: $blocker, onDismiss: { Task { await reviewAgain() } }) { editor in
                ConversionView(editor: editor)
            }
            .confirmationDialog(
                "Dieses statische Lease auf dem TFK Router wirklich löschen?",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { lease in
                Button("Lease löschen", role: .destructive) {
                    Task {
                        _ = await model.deleteReservation(lease)
                        await reviewAgain()
                    }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: { lease in
                Text(verbatim: "\(lease.hostname) · \(lease.ip) · \(lease.mac)")
            }
            .task {
                ensureNetwork()
                if !isRemote, snapshot == nil {
                    snapshot = await model.conversionSnapshot()
                }
            }
            .task(id: remoteReviewKey) {
                ensureNetwork()
                guard isRemote else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await runRemoteReview()
            }
            .onAppear { model.beginReview() }
            .onDisappear { model.endReview() }
        }
    }

    private func ensureNetwork() {
        let networks = model.availableNetworks
        if !networks.contains(network) {
            network = networks.first ?? network
        }
    }

    // MARK: - Direct conflict section

    @ViewBuilder
    private var directConflictSections: some View {
        if let directProblem, original != nil || review?.hasConflict != true {
            Section {
                Text(AppModel.message(for: directProblem))
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        if let review, review.hasConflict {
            Section {
                if let owner = review.exists {
                    conflictRow(
                        title: L10n.s("Bereits reserviert"),
                        owner: owner,
                        suggestion: nil,
                        adopt: nil
                    )
                }
                if let owner = review.ipOwner {
                    conflictRow(
                        title: L10n.s("IP vergeben"),
                        owner: owner,
                        suggestion: review.freeIP.map { L10nF("Vorgeschlagene IP {} verwenden", $0.description) }
                    ) {
                        if let free = review.freeIP { ip = free.description }
                    }
                }
                if let owner = review.nameOwner {
                    conflictRow(
                        title: L10n.s("Name vergeben"),
                        owner: owner,
                        suggestion: review.freeName.map { L10nF("Vorgeschlagenen Namen {} verwenden", $0) }
                    ) {
                        if let free = review.freeName { name = free }
                    }
                }
                if let owner = review.macOwner {
                    conflictRow(
                        title: L10n.s("MAC vergeben"),
                        owner: owner,
                        suggestion: nil,
                        adopt: nil
                    )
                }
            } header: {
                Text("Konflikte")
            } footer: {
                Text("Das störende Lease bearbeiten oder löschen oder hier andere Werte eintragen.")
            }
        }
    }

    // MARK: - Remote review section

    @ViewBuilder
    private var remoteSections: some View {
        if let report = remoteReport {
            if report.exists != nil || report.ip != nil || report.name != nil || report.mac != nil
                || report.leaseValid == false || remoteReviewError != nil
                || (original != nil && report.update?.ok != true) {
                Section {
                    if let exists = report.exists {
                        conflictRow(
                            title: L10n.s("Bereits reserviert"),
                            owner: lease(from: exists),
                            suggestion: nil,
                            adopt: nil
                        )
                    }
                    if let owner = report.ip {
                        conflictRow(
                            title: L10n.s("IP vergeben"),
                            owner: lease(from: owner),
                            suggestion: report.freeIP.map { L10nF("Vorgeschlagene IP {} verwenden", $0) }
                        ) {
                            if let free = report.freeIP { ip = free }
                        }
                    }
                    if let owner = report.name {
                        conflictRow(
                            title: L10n.s("Name vergeben"),
                            owner: lease(from: owner),
                            suggestion: report.freeName.map { L10nF("Vorgeschlagenen Namen {} verwenden", $0) }
                        ) {
                            if let free = report.freeName { name = free }
                        }
                    }
                    if let owner = report.mac {
                        conflictRow(
                            title: L10n.s("MAC vergeben"),
                            owner: lease(from: owner),
                            suggestion: nil,
                            adopt: nil
                        )
                    }
                    if let error = report.leaseError, !error.isEmpty {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if let target = report.target, report.targetOnNetwork == true, original == nil {
                        Text(L10nF(
                            "Bestehende Reservierung aktualisieren · {}",
                            "\(target.name) · \(target.ip) · \(target.mac)"
                        ))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    if original == nil, !canAddRemote, let error = report.add?.error, !error.isEmpty,
                       report.targetOnNetwork != true || remoteAction == .add {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if !canUpdateRemote, let error = report.update?.error, !error.isEmpty,
                       original != nil || (report.targetOnNetwork == true && remoteAction == .update) {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Konflikte")
                } footer: {
                    Text("Das störende Lease bearbeiten oder löschen oder hier andere Werte eintragen.")
                }
            }

            Section {
                if original != nil {
                    Text(verbatim: report.update?.description ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if canAddRemote && canUpdateRemote {
                    Picker("Aktion", selection: $remoteAction) {
                        Text("Hinzufügen").tag(RemoteMoveAction.add)
                        Text("Aktualisieren").tag(RemoteMoveAction.update)
                    }
                    .pickerStyle(.segmented)
                } else if canUpdateRemote {
                    Text("Statischen Eintrag aktualisieren")
                        .font(.footnote)
                }
                if original == nil && canUpdateRemote && (remoteAction == .update || !canAddRemote) {
                    Toggle("IP aktualisieren", isOn: $updateIP)
                    Toggle("MAC aktualisieren", isOn: $updateMAC)
                    if let description = report.update?.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if original == nil && canAddRemote && (remoteAction == .add || !canUpdateRemote),
                   let description = report.add?.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Aktion")
            }
        }
        if let error = remoteReviewError, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        if remoteIsReviewing && remoteReport != nil {
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Bestand wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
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
                    Text(verbatim: "\(owner.hostname.isEmpty ? L10n.s("Ohne Namen") : owner.hostname) · \(owner.ip) · \(owner.mac)")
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
            if let lease = model.managedLease(matching: owner) {
                HStack(spacing: 16) {
                    Button("Bearbeiten") { blocker = .edit(lease) }
                    Button("Löschen", role: .destructive) { deleteTarget = lease }
                }
                .font(.footnote)
                // Without a style of their own, all buttons of a form row fire together.
                .buttonStyle(.borderless)
                .disabled(isSaving || model.isWriting)
            }
        }
        .padding(.vertical, 2)
    }

    private func lease(from dto: RemoteLeaseDTO) -> Lease {
        Lease(
            network: network,
            ip: dto.ip,
            mac: dto.mac,
            hostname: dto.name,
            kind: .staticReservation
        )
    }

    private func remoteRequest(action: String? = nil) -> RemoteLeaseMoveRequest? {
        guard let index = model.remoteNetworkIndex(for: network) else { return nil }
        var request = RemoteLeaseMoveRequest(
            network: index,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            ip: ip.trimmingCharacters(in: .whitespacesAndNewlines),
            mac: mac.trimmingCharacters(in: .whitespacesAndNewlines),
            updateIP: updateIP,
            updateMAC: updateMAC,
            action: action,
            original: original.map { RemoteLeaseDTO(name: $0.hostname, ip: $0.ip, mac: $0.mac) }
        )
        request.iface = model.remoteInterface(at: index)
        return request
    }

    private func runRemoteReview() async {
        guard isRemote, !isSaving else { return }
        guard let request = remoteRequest() else {
            remoteReviewError = L10n.s("Netz nicht gefunden.")
            remoteReport = nil
            return
        }
        remoteIsReviewing = true
        defer { remoteIsReviewing = false }
        do {
            let report = try await model.reviewRemoteLeaseMove(request)
            guard !Task.isCancelled else { return }
            remoteReport = report
            remoteReviewError = nil
            guard original == nil else { return }
            if remoteAction == .add && !canAddRemote && canUpdateRemote {
                remoteAction = .update
            } else if remoteAction == .update && !canUpdateRemote && canAddRemote {
                remoteAction = .add
            }
        } catch is CancellationError {
            return
        } catch {
            remoteReport = nil
            remoteReviewError = AppModel.message(for: error)
        }
    }

    private func applyRemote() async {
        guard let request = remoteRequest() else { return }
        guard canApplyRemote else { return }
        isSaving = true
        remoteApplyError = nil
        defer { isSaving = false }
        do {
            _ = try await model.applyRemoteLeaseMove(request, action: remoteAction.rawValue)
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            remoteApplyError = AppModel.message(for: error)
            // Leases were already refreshed by the model after the failure; re-review the draft.
            isSaving = false
            await runRemoteReview()
        }
    }

    private func saveDirect() async {
        if await model.saveReservation(draft, action: action) {
            dismiss()
        } else {
            // Something may have changed on the router meanwhile.
            await reviewAgain()
        }
    }

    /// Check the entered values again after the reservations changed.
    private func reviewAgain() async {
        if isRemote {
            await runRemoteReview()
        } else {
            snapshot = await model.conversionSnapshot()
        }
    }
}
