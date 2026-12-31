import AppKit
import CodexBarCore
import SwiftUI

struct RemoteCostNodesSettingsSection: View {
    @Bindable var settings: SettingsStore
    @State private var editingNode: RemoteCostNodeConfig?
    @State private var isAddingNode = false
    @State private var testingNodeIDs: Set<String> = []
    @State private var testResults: [String: RemoteCostNodeTestResult] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(OrcaStrings.remoteNodesSectionTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    self.isAddingNode = true
                } label: {
                    Label(OrcaStrings.remoteNodesAddButton, systemImage: "plus")
                }
                .controlSize(.small)
                .accessibilityIdentifier("remote-cost-nodes-add-button")
            }

            if self.settings.remoteCostNodes.isEmpty {
                Text(OrcaStrings.remoteNodesEmptyHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(self.settings.remoteCostNodes) { node in
                        self.nodeRow(node)
                    }
                }
            }
        }
        .padding(.top, 4)
        .sheet(isPresented: self.$isAddingNode) {
            RemoteCostNodeEditorSheet(
                initialNode: nil,
                onSave: { newNode in
                    var updated = self.settings.remoteCostNodes
                    updated.append(newNode)
                    self.settings.remoteCostNodes = updated
                    self.isAddingNode = false
                },
                onCancel: {
                    self.isAddingNode = false
                })
        }
        .sheet(item: self.$editingNode) { target in
            RemoteCostNodeEditorSheet(
                initialNode: target,
                onSave: { edited in
                    var updated = self.settings.remoteCostNodes
                    if let index = updated.firstIndex(where: { $0.id == edited.id }) {
                        updated[index] = edited
                    } else {
                        updated.append(edited)
                    }
                    self.settings.remoteCostNodes = updated
                    self.testResults.removeValue(forKey: edited.id)
                    self.editingNode = nil
                },
                onCancel: {
                    self.editingNode = nil
                })
        }
    }

    @ViewBuilder
    private func nodeRow(_ node: RemoteCostNodeConfig) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle(isOn: self.enabledBinding(for: node)) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.displayName)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if let result = self.testResults[node.id] {
                            self.statusBadge(result)
                        }
                    }
                    Text(node.normalizedBaseURL()?.absoluteString ?? node.baseURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Spacer(minLength: 0)

            Button {
                self.runTest(for: node)
            } label: {
                if self.testingNodeIDs.contains(node.id) {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(OrcaStrings.remoteNodesTestButton)
                }
            }
            .controlSize(.small)
            .disabled(self.testingNodeIDs.contains(node.id))

            Button(OrcaStrings.remoteNodesEditButton) {
                self.editingNode = node
            }
            .controlSize(.small)

            Button(role: .destructive) {
                var updated = self.settings.remoteCostNodes
                updated.removeAll { $0.id == node.id }
                self.settings.remoteCostNodes = updated
                self.testResults.removeValue(forKey: node.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(OrcaStrings.remoteNodesDeleteButton)
            .accessibilityLabel(OrcaStrings.remoteNodesDeleteButton)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func statusBadge(_ result: RemoteCostNodeTestResult) -> some View {
        if result.reachable, result.authorized, result.errorMessage == nil {
            Text(OrcaStrings.remoteNodesTestSuccess(
                providers: result.providerCount,
                version: result.serverVersion))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.green)
        } else {
            Text(result.errorMessage ?? OrcaStrings.remoteNodesTestFailed)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.orange)
                .lineLimit(1)
        }
    }

    private func enabledBinding(for node: RemoteCostNodeConfig) -> Binding<Bool> {
        Binding(
            get: {
                self.settings.remoteCostNodes.first(where: { $0.id == node.id })?.enabled ?? node.enabled
            },
            set: { isEnabled in
                var updated = self.settings.remoteCostNodes
                if let index = updated.firstIndex(where: { $0.id == node.id }) {
                    updated[index].enabled = isEnabled
                    self.settings.remoteCostNodes = updated
                }
            })
    }

    private func runTest(for node: RemoteCostNodeConfig) {
        self.testingNodeIDs.insert(node.id)
        Task {
            let result = await RemoteCostNodeFetcher.testConnection(node: node)
            self.testingNodeIDs.remove(node.id)
            self.testResults[node.id] = result
        }
    }
}

private struct RemoteCostNodeEditorSheet: View {
    let initialNode: RemoteCostNodeConfig?
    let onSave: (RemoteCostNodeConfig) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var baseURL: String
    @State private var bearerToken: String
    @State private var enabled: Bool

    init(
        initialNode: RemoteCostNodeConfig?,
        onSave: @escaping (RemoteCostNodeConfig) -> Void,
        onCancel: @escaping () -> Void)
    {
        self.initialNode = initialNode
        self.onSave = onSave
        self.onCancel = onCancel
        self._name = State(initialValue: initialNode?.name ?? "")
        self._baseURL = State(initialValue: initialNode?.baseURL ?? "http://")
        self._bearerToken = State(initialValue: initialNode?.bearerToken ?? "")
        self._enabled = State(initialValue: initialNode?.enabled ?? true)
    }

    private var candidate: RemoteCostNodeConfig {
        RemoteCostNodeConfig(
            id: self.initialNode?.id ?? UUID().uuidString.lowercased(),
            name: self.name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: self.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            bearerToken: self.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: self.enabled)
    }

    private var canSave: Bool {
        self.candidate.normalizedBaseURL() != nil
    }

    private var linuxCommandExample: String {
        let token = self.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownToken = token.isEmpty ? "<YOUR_TOKEN>" : token
        let port = self.candidate.normalizedBaseURL()?.port ?? 8080
        return "codexbar serve --host 0.0.0.0 --port \(port) --token '\(shownToken)'"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(self.initialNode == nil ? OrcaStrings.remoteNodesAddSheetTitle : OrcaStrings.remoteNodesEditSheetTitle)
                .font(.headline)

            Form {
                TextField(OrcaStrings.remoteNodesNameLabel, text: self.$name)
                    .textFieldStyle(.roundedBorder)
                TextField(OrcaStrings.remoteNodesURLLabel, text: self.$baseURL)
                    .textFieldStyle(.roundedBorder)
                SecureField(OrcaStrings.remoteNodesTokenLabel, text: self.$bearerToken)
                    .textFieldStyle(.roundedBorder)
                Toggle(OrcaStrings.remoteNodesEnabledLabel, isOn: self.$enabled)
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(OrcaStrings.remoteNodesLinuxCommandHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(OrcaStrings.remoteNodesCopyCommand) {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(self.linuxCommandExample, forType: .string)
                    }
                    .controlSize(.mini)
                }
                Text(self.linuxCommandExample)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack {
                Spacer()
                Button(L("Cancel"), action: self.onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(OrcaStrings.remoteNodesSaveButton) {
                    self.onSave(self.candidate)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!self.canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
