import AppKit
import CodexBarCore
import SwiftUI

@MainActor
struct ProviderOrderSettingsSection: View {
    @Bindable var settings: SettingsStore
    let store: UsageStore
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let ordered = self.displayedEnabledProviders
        Section {
            if self.settings.providersSortedByWeeklyReset {
                Text(OrcaStrings.providerOrderWeeklyResetNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if ordered.count < 2 {
                Text(OrcaStrings.providerOrderEmptyState)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(ordered.enumerated()), id: \.element) { index, instanceID in
                    self.providerRow(instanceID: instanceID, index: index, ordered: ordered)
                }
            }
        } header: {
            HStack {
                Text(OrcaStrings.providerOrderSectionTitle)
                Spacer()
                if self.settings.canRestoreDefaultProviderOrder {
                    Button(L("Restore default order")) {
                        if self.settings.restoreDefaultProviderOrder() {
                            self.settings.registerProviderOrderUndo(in: self.undoManager)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        } footer: {
            SettingsSectionFooter(OrcaStrings.providerOrderFooter)
        }
    }

    private var displayedEnabledProviders: [ProviderInstanceID] {
        let present = Set(self.settings.orderedProviders())
        let enabled = self.store.enabledProvidersForDisplay().filter { present.contains($0) }
        if self.settings.providersSortedByWeeklyReset {
            return self.store.providersOrderedByWeeklyReset(enabled)
        }
        return enabled
    }

    private func providerRow(
        instanceID: ProviderInstanceID,
        index: Int,
        ordered: [ProviderInstanceID]) -> some View
    {
        let isFirst = index == 0
        let isLast = index == ordered.count - 1
        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 18, alignment: .trailing)

            self.providerIcon(for: instanceID)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)

            Text(self.providerDisplayName(for: instanceID))

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                Button {
                    self.move(instanceID, direction: .top, in: ordered)
                } label: {
                    Image(systemName: "arrow.up.to.line")
                }
                .disabled(isFirst)
                .help(OrcaStrings.providerOrderMoveToTop)
                .accessibilityLabel(OrcaStrings.providerOrderMoveToTop)

                Button {
                    self.move(instanceID, direction: .up, in: ordered)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(isFirst)
                .help(OrcaStrings.providerOrderMoveUp)
                .accessibilityLabel(OrcaStrings.providerOrderMoveUp)

                Button {
                    self.move(instanceID, direction: .down, in: ordered)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(isLast)
                .help(OrcaStrings.providerOrderMoveDown)
                .accessibilityLabel(OrcaStrings.providerOrderMoveDown)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("provider-order-row-\(instanceID.rawValue)")
    }

    private func move(
        _ instanceID: ProviderInstanceID,
        direction: ProviderOrderMoveDirection,
        in ordered: [ProviderInstanceID])
    {
        if self.settings.moveEnabledProvider(instanceID, direction: direction, in: ordered) {
            self.settings.registerProviderOrderUndo(in: self.undoManager)
        }
    }

    private func providerIcon(for instanceID: ProviderInstanceID) -> Image {
        if let provider = instanceID.firstPartyProvider,
           let image = ProviderBrandIcon.image(for: provider)
        {
            return Image(nsImage: image)
        }
        if let plugin = UserProviderPluginRegistry.plugin(for: instanceID),
           let image = ProviderBrandIcon.image(for: plugin)
        {
            return Image(nsImage: image)
        }
        return Image(systemName: "circle.dotted")
    }

    private func providerDisplayName(for instanceID: ProviderInstanceID) -> String {
        if let provider = instanceID.firstPartyProvider {
            return ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName
        }
        return UserProviderPluginRegistry.plugin(for: instanceID)?.manifest.name ?? instanceID.rawValue
    }
}
