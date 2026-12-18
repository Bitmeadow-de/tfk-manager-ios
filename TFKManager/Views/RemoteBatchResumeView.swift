import SwiftUI
import TFKManagerCore

/// Shown on relaunch (or after leaving an interrupted batch) so a server-side live batch is
/// either resumed with `batch/run` until done or cancelled with `batch/cancel`, recording the abort.
struct RemoteBatchResumeView: View {
    let flag: RemoteLiveBatchFlag

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsCancel = false

    private var isRunning: Bool { model.remoteBatchRunning }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Ein Stapel wurde unterbrochen. Fortsetzen oder abbrechen, damit der Abbruch im Verlauf aufgezeichnet wird.")
                        .font(.footnote)
                    LabeledContent("Gerät") {
                        Text(model.remoteProfile.deviceName.isEmpty ? "–" : model.remoteProfile.deviceName)
                    }
                    if !flag.label.isEmpty {
                        LabeledContent("Netz", value: flag.label)
                    }
                    LabeledContent("Vorgänge", value: "\(flag.total)")
                } header: {
                    Text("Unvollständiger Stapel gefunden")
                }

                if isRunning || !model.remoteBatchLines.isEmpty {
                    Section {
                        if isRunning {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(model.remoteBatchStatusMessage ?? L10n.s("Stapel wird in Teilen ausgeführt…"))
                                    .font(.footnote)
                            }
                        }
                        if model.remoteBatchProgressTotal > 0 {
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
                    }
                    if !model.remoteBatchLines.isEmpty {
                        Section {
                            ForEach(Array(model.remoteBatchLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        } header: {
                            Text("Laufende Stapelergebnisse")
                        }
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

                if let message = model.remoteBatchInterruptedMessage, !message.isEmpty {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if let message = model.remoteBatchStatusMessage, !isRunning {
                    Section {
                        Label(message, systemImage: "info.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if model.remoteBatchHaltHeadline == nil, model.remoteLiveBatch != nil || isRunning {
                    Section {
                        if isRunning {
                            Button(role: .destructive) {
                                confirmsCancel = true
                            } label: {
                                Label("Restliche abbrechen", systemImage: "stop.fill")
                            }
                        } else {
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
                        }
                    } footer: {
                        if isRunning {
                            Text("Die Änderungen werden nacheinander auf den TFK Router geschrieben. Bei einem unklaren Ergebnis wird der Rest übersprungen.")
                        }
                    }
                }

                Section {
                    Button("Schließen") {
                        model.remoteResumePrompt = nil
                        dismiss()
                    }
                    .disabled(isRunning)
                }
            }
            .navigationTitle("Stapel fortsetzen")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isRunning)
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
            .onDisappear {
                model.remoteResumePrompt = nil
            }
        }
    }
}
