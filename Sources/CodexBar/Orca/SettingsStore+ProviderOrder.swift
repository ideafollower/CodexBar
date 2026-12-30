import CodexBarCore
import Foundation
import SwiftUI

enum ProviderOrderMoveDirection: Equatable {
    case up
    case down
    case top
}

extension SettingsStore {
    @discardableResult
    func moveEnabledProvider(
        _ id: ProviderInstanceID,
        direction: ProviderOrderMoveDirection,
        in enabledOrder: [ProviderInstanceID]) -> Bool
    {
        guard let index = enabledOrder.firstIndex(of: id) else { return false }
        let toOffset: Int
        switch direction {
        case .up:
            guard index > 0 else { return false }
            toOffset = index - 1
        case .down:
            guard index + 1 < enabledOrder.count else { return false }
            toOffset = index + 2
        case .top:
            guard index > 0 else { return false }
            toOffset = 0
        }
        return self.moveEnabledProviders(enabledOrder, fromOffsets: IndexSet(integer: index), toOffset: toOffset)
    }

    @discardableResult
    func moveEnabledProviders(
        _ enabledOrder: [ProviderInstanceID],
        fromOffsets: IndexSet,
        toOffset: Int) -> Bool
    {
        let before = self.configSnapshot.orderedProviders()
        let present = Set(before)
        let filteredOrder = enabledOrder.filter { present.contains($0) }
        guard filteredOrder.count == enabledOrder.count,
              !fromOffsets.isEmpty,
              fromOffsets.allSatisfy({ filteredOrder.indices.contains($0) }),
              (0...filteredOrder.count).contains(toOffset)
        else { return false }

        var reordered = filteredOrder
        reordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
        guard let after = ProviderOrderMutation.merging(visibleOrder: reordered, into: before) else {
            return false
        }

        let alphabetical = self.providersSortedAlphabetically
        let weeklyReset = self.providersSortedByWeeklyReset
        guard after != before || alphabetical || weeklyReset else { return false }

        self.setProviderOrder(after)
        if alphabetical { self.providersSortedAlphabetically = false }
        if weeklyReset { self.providersSortedByWeeklyReset = false }
        self.providerOrderUndo = ProviderOrderUndo(
            before: before,
            after: self.configSnapshot.orderedProviders(),
            restoreSort: (alphabetical || weeklyReset)
                ? (alphabetical: alphabetical, weeklyReset: weeklyReset)
                : nil)
        return true
    }
}
