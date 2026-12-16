//
//  FriendsViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class FriendsViewModel {
    var searchText: String = ""

    func summary(for friends: [Friend]) -> FriendLedgerSummary {
        LedgerCalculator.friendSummary(from: friends)
    }

    func filteredAndSortedFriends(_ friends: [Friend]) -> [Friend] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Precompute derived balances once O(entries) instead of recomputing inside O(N log N) comparator.
        return friends
            .compactMap { friend -> (friend: Friend, hasBalance: Bool)? in
                if !query.isEmpty && !friend.name.localizedCaseInsensitiveContains(query) {
                    return nil
                }
                return (friend, friend.balance != .zero)
            }
            .sorted { lhs, rhs in
                if lhs.hasBalance != rhs.hasBalance {
                    return lhs.hasBalance
                }
                return lhs.friend.name.localizedCaseInsensitiveCompare(rhs.friend.name) == .orderedAscending
            }
            .map(\.friend)
    }

    func deleteFriend(_ friend: Friend, in modelContext: ModelContext) -> String? {
        do {
            try FriendLedgerService.deleteFriend(friend, in: modelContext)
            return nil
        } catch let error as FriendLedgerService.LedgerError {
            return error.localizedDescription
        } catch {
            return "Unable to delete friend. Please try again."
        }
    }
}
