import SwiftUI
import TFKManagerCore

/// Server-authoritative remote batch review: `batch/prepare`, `batch/apply` dry run and live
/// queueing, chunked `batch/run`, `batch/cancel`, durability across interruptions.
struct RemoteBulkReviewView: View {
    let network: String
    let payload: RemoteInventorySourcePayload

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var prepareResponse: RemoteBatchPrepareResponse?
    @State private var choices: [RemoteBatchChoice] = []
    @State private var selectedIds: Set<Int> = []
    @State private var ignored: [String] = []
    @State private var ignoredAcknowledged = true
    @State private var isPreparing = false
    @State private var loadError: String?
    @State private var dryRun = true
    @State private var confirmed = false
    @State private var previewLines: [String] = []
    @State private var isWorking = false
    @State private var actionError: String?
    @State private var staleMessage: String?
    @State private var confirmsCancel = false
    @State private var liveFinished = false

    private var busy: Bool {
        isPreparing || isWorking || model.remoteBatchRunning
    }

    private var hasPendingLiveBatch: Bool {
        model.remoteLiveBatch != nil && !model.remoteBatchRunning && model.remoteBatchHaltHeadline == nil
    }

    private var canRun: Bool {
        guard !busy, !liveFinished, !hasPendingLiveBatch, prepareResponse != nil, !choices.isEmpty,
              !selectedIds.isEmpty, ignoredAcknowledged else { return false }
        return dryRun || confirmed
    }

    var body: some View {
        NavigationStack {
            List {
                if let staleMessage {
                    Section {
                        Label(staleMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if let loadError {
                    Section {
                        Label(loadError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("Stapel erneut vorbereiten") {
                            Task { await prepare() }
                        }
                    }
                }
                if isPreparing && prepareResponse == nil {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Stapel wird vorbereitet…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if prepareResponse != nil {
                    if choices.isEmpty {
                        Section {
                            Text("Keine Änderungen nötig.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        if !ignored.isEmpty {
                            ignoredSection
                        }
                        selectionSection
                        runSection
                    }
                }
                if let message = actionError, !message.isEmpty {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                liveBatchSections
                if !previewLines.isEmpty {
                    Section {
                        ForEach(Array(previewLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(color(for: line))
                                .textSelection(.enabled)
                        }
                    } header: {
                        Text(dryRun ? "Vorschau" : "Ergebnis")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10nF("Statische Änderungen prüfen · {}", prepareResponse?.label ?? network))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.remoteBatchRunning {
                        Button("Abbrechen") { confirmsCancel = true }
                    } else {
                        Button("Schließen") { dismiss() }
                            .disabled(busy)
                    }
                }
            }
            .interactiveDismissDisabled(busy)
            .onAppear {
                model.beginReview()
                model.remoteBatchSheetActive = true
                Task { await prepare() }
            }
            .onDisappear {
                model.endReview()
                model.remoteBatchSheetActive = false
                if model.remoteLiveBatch != nil && !model.remoteBatchRunning && model.remoteBatchHaltHeadline == nil {
                    model.promptRemoteBatchResumeIfNeeded()
                }
            }
            .confirmationDialog(
                L10n.s("Restliche Vorgänge abbrechen? Der laufende Schreibvorgang wird nicht abgebrochen."),
                isPresented: $confirmsCancel,
                titleVisibility: .visible
            ) {
                Button("Restliche abbrechen", role: .destructive) {
                    Task { await model.cancelRemoteLiveBatch() }
                }
                Button("Abbrechen", role: .cancel) {}
            }
        }
    }

    // MARK: - Sections

    private var ignoredSection: some View {
        Section {
            ForEach(Array(ignored.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Toggle("Ich habe die ignorierten Zeilen geprüft. Mit gültigen Leases fortfahren.", isOn: $ignoredAcknowledged)
                .disabled(busy)
        } header: {
            Text(L10nF("{} ignorierte CSV-Zeilen", "\(ignored.count)"))
        }
    }

    private var selectionSection: some View {
        Section {
            HStack {
                Text(verbatim: "\(selectedIds.count) / \(choices.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if selectedIds.count == choices.count {
                        selectedIds = []
                    } else {
                        selectedIds = Set(choices.map(\.id))
                    }
                    confirmed = false
                    previewLines = []
                } label: {
                    Text(selectedIds.count == choices.count ? L10n.s("Alle abwählen") : L10n.s("Alle auswählen"))
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(busy)
            }

            ForEach(choices) { choice in
                choiceRow(choice)
            }
        } header: {
            Text("Änderungen")
        } footer: {
            Text("Hinzufügen legt neue Reservierungen an, Löschen löscht Reservierungen, die nicht mehr in der Eingehenden Liste stehen. Konflikte werden aktualisiert.")
        }
    }

    private func choiceRow(_ choice: RemoteBatchChoice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { selectedIds.contains(choice.id) },
                set: { isOn in
                    if isOn { selectedIds.insert(choice.id) } else { selectedIds.remove(choice.id) }
                    confirmed = false
                    previewLines = []
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choiceTitle(choice))
                    if let description = choice.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(busy)
            ForEach(Array(choice.resolvedBlockers.enumerated()), id: \.offset) { _, blocker in
                Text(verbatim: "⚠︎ " + L10nF(
                    "Diese Aktualisierung löscht außerdem {} · {} · {}",
                    blocker.name,
                    blocker.ip,
                    blocker.mac
                ))
                .font(.caption2)
                .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 1)
    }

    private var runSection: some View {
        Section {
            Toggle("Probelauf", isOn: $dryRun)
                .disabled(busy)
                .onChange(of: dryRun) { _, _ in
                    confirmed = false
                    previewLines = []
                    actionError = nil
                }
            if !dryRun {
                Text(L10nF(
                    "Ziel: {} · {}",
                    model.remoteProfile.iservUser.isEmpty ? model.remoteProfile.instance : model.remoteProfile.iservUser,
                    prepareResponse?.label ?? network
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                Toggle("Ich bestätige die ausgewählten Änderungen", isOn: $confirmed)
                    .disabled(busy)
            }
            Button(role: dryRun ? nil : .destructive) {
                Task { await run() }
            } label: {
                if busy && !model.remoteBatchRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Wird ausgeführt…")
                    }
                } else {
                    Text(dryRun ? L10n.s("Vorschau ausführen") : L10n.s("Ausgewählte Änderungen anwenden"))
                }
            }
            .disabled(!canRun)
        } footer: {
            Text("Die Änderungen werden nacheinander auf den TFK Router geschrieben. Bei einem unklaren Ergebnis wird der Rest übersprungen.")
        }
    }

    @ViewBuilder
    private var liveBatchSections: some View {
        if model.remoteBatchRunning {
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(model.remoteBatchStatusMessage ?? L10n.s("Stapel wird in Teilen ausgeführt…"))
                        .font(.footnote)
                }
                if model.remoteBatchProgressTotal > 0 {
                    ProgressView(
                        value: Double(min(model.remoteBatchProgressDone, model.remoteBatchProgressTotal)),
                        total: Double(max(model.remoteBatchProgressTotal, 1))
                    )
                    Text(verbatim: "\(model.remoteBatchProgressDone) / \(model.remoteBatchProgressTotal)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let counts = model.remoteBatchLastCounts {
                    Text(L10nF(
                        "{} OK · {} abgelehnt · {} übersprungen · {} unbestätigt",
                        "\(counts.ok ?? 0)",
                        "\(counts.rejected ?? 0)",
                        "\(counts.skipped ?? 0)",
                        "\(counts.uncertain ?? 0)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Button(role: .destructive) {
                    confirmsCancel = true
                } label: {
                    Label("Restliche abbrechen", systemImage: "stop.fill")
                }
            } header: {
                Text("Laufende Stapelergebnisse")
            }
        } else if hasPendingLiveBatch {
            Section {
                if let interrupted = model.remoteBatchInterruptedMessage, !interrupted.isEmpty {
                    Label(interrupted, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button {
                    Task { await model.runRemoteLiveBatch() }
                } label: {
                    Label("Stapel fortsetzen", systemImage: "play.fill")
                }
                Button(role: .destructive) {
                    confirmsCancel = true
                } label: {
                    Label("Restliche abbrechen", systemImage: "stop.fill")
                }
            } header: {
                Text("Unvollständiger Stapel gefunden")
            } footer: {
                Text("Ein Stapel wurde unterbrochen. Fortsetzen oder abbrechen, damit der Abbruch im Verlauf aufgezeichnet wird.")
            }
        }

        if let headline = model.remoteBatchHaltHeadline {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline)
                            .fontWeight(.semibold)
                        if let detail = model.remoteBatchHaltDetail, !detail.isEmpty {
                            Text(detail)
                                .font(.footnote)
                        }
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.orange)
            } header: {
                Text("Stapel angehalten")
            }
        }

        if let message = model.remoteBatchStatusMessage, !model.remoteBatchRunning,
           !message.isEmpty, model.remoteBatchHaltHeadline == nil {
            Section {
                Label(message, systemImage: "info.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        if !model.remoteBatchLines.isEmpty {
            Section {
                ForEach(Array(model.remoteBatchLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(color(for: line))
                        .textSelection(.enabled)
                }
            } header: {
                Text(model.remoteBatchRunning ? "Laufende Stapelergebnisse" : "Ergebnis")
            }
        }
    }

    // MARK: - Actions

    private func prepare(showLoading: Bool = true) async {
        guard !isPreparing else { return }
        isPreparing = true
        if showLoading { loadError = nil }
        defer { isPreparing = false }
        do {
            let response = try await model.remotePrepareBatch(payload)
            prepareResponse = response
            let filtered = (response.choices ?? []).filter { $0.knownVerb != nil }
            choices = filtered
            selectedIds = Set(filtered.filter { $0.selected == true }.map(\.id))
            ignored = response.ignored ?? []
            ignoredAcknowledged = ignored.isEmpty
            previewLines = []
            actionError = nil
            liveFinished = false
            if showLoading { staleMessage = nil }
            if showLoading { loadError = nil }
        } catch is CancellationError {
            return
        } catch {
            loadError = AppModel.message(for: error)
            prepareResponse = nil
            choices = []
            selectedIds = []
            ignored = []
        }
    }

    private func run() async {
        guard canRun else { return }
        actionError = nil
        staleMessage = nil
        if dryRun {
            isWorking = true
            defer { isWorking = false }
            do {
                let response = try await model.remoteApplyBatch(selected: selectedIds.sorted(), dryRun: true)
                if response.ok {
                    previewLines = response.lines ?? []
                    await model.loadRemoteHistory()
                } else {
                    await handleApplyFailure(response)
                }
            } catch is CancellationError {
                return
            } catch {
                actionError = AppModel.message(for: error)
                if (error as? RemoteOperationError)?.isUncertain == true {
                    _ = await model.refreshLeases()
                }
            }
            return
        }

        guard confirmed else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            // Safe default first: dry run validates and logs the preview without queueing.
            let preview = try await model.remoteApplyBatch(selected: selectedIds.sorted(), dryRun: true)
            if !preview.ok {
                await handleApplyFailure(preview)
                return
            }
            previewLines = preview.lines ?? []
            let live = try await model.remoteApplyBatch(selected: selectedIds.sorted(), dryRun: false)
            if !live.ok {
                await handleApplyFailure(live)
                return
            }
            let total = live.total ?? selectedIds.count
            model.beginRemoteLiveBatch(total: total, label: prepareResponse?.label ?? network)
            previewLines = []
            liveFinished = false
            isWorking = false
            await model.runRemoteLiveBatch()
            isWorking = true
            liveFinished = model.remoteLiveBatch == nil && model.remoteBatchInterruptedMessage == nil
        } catch is CancellationError {
            return
        } catch {
            actionError = AppModel.message(for: error)
            _ = await model.refreshLeases()
            // Refresh/re-prepare so stale data is not re-submitted silently.
            await prepare(showLoading: false)
        }
    }

    private func handleApplyFailure(_ response: RemoteBatchApplyResponse) async {
        if response.stale == true {
            let detail = response.error?.isEmpty == false ? response.error! : nil
            staleMessage = L10n.s("Die Live-Leases haben sich geändert. Der vorbereitete Stapel wurde verworfen. Bitte den Stapel erneut vorbereiten.")
                + (detail.map { " " + $0 } ?? "")
            previewLines = []
            confirmed = false
            _ = await model.refreshLeases()
            await prepare(showLoading: false)
            return
        }
        if response.uncertain == true {
            actionError = L10n.s("Das Ergebnis des Schreibvorgangs ist unklar. Nicht automatisch wiederholen; zuerst den Bestand aktualisieren und prüfen.")
            _ = await model.refreshLeases()
            return
        }
        actionError = response.error?.isEmpty == false ? response.error! : RemoteErrorText.operationFailure(response.flags)
    }

    // MARK: - Text helpers

    private func verbTitle(_ verb: BulkVerb?) -> String {
        switch verb {
        case .add: L10n.s("Hinzufügen")
        case .update: L10n.s("Aktualisieren")
        case .delete: L10n.s("Löschen")
        case nil: ""
        }
    }

    private func choiceTitle(_ choice: RemoteBatchChoice) -> String {
        let verb = verbTitle(choice.knownVerb)
        let lease = choice.resolvedLease
        if choice.knownVerb == .update, let old = choice.old {
            return "\(verb) \(old.name) · \(old.ip) · \(old.mac) → \(lease.name) · \(lease.ip) · \(lease.mac)"
        }
        return "\(verb) \(lease.name) · \(lease.ip) · \(lease.mac)"
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("OK") || line.hasPrefix("Probelauf") { return .secondary }
        if line.hasPrefix("Abgelehnt") || line.hasPrefix("Unbestätigt") || line.hasPrefix("Vorprüfung") {
            return .red
        }
        if line.hasPrefix("Abgebrochen") { return .orange }
        return .primary
    }
}
