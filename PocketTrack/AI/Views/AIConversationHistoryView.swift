//
//  AIConversationHistoryView.swift
//  PocketTrack
//
//  Manages saved offline AI conversations and saved multi-step financial goals.
//

import SwiftUI

struct AIConversationHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var chatStorage = AIChatStorageService.shared
    let onSelectConversation: (AIConversation) -> Void

    @State private var selectedSegment = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $selectedSegment) {
                    Text("Conversations").tag(0)
                    Text("Saved Goals").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()

                if selectedSegment == 0 {
                    conversationsList
                } else {
                    plansList
                }
            }
            .scrollContentBackground(.hidden)
            .background(EmeraldFlowBackdrop())
            .navigationTitle("AI History & Goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var conversationsList: some View {
        if chatStorage.conversations.isEmpty {
            ContentUnavailableView(
                "No Saved Conversations",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Offline conversations appear here unless Ephemeral Mode is active.")
            )
        } else {
            List {
                ForEach(chatStorage.conversations) { conv in
                    Button {
                        guard !chatStorage.isConversationDeleted(conv.id) else { return }
                        onSelectConversation(conv)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(conv.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack {
                                Text("\(conv.messages.count) messages • \(conv.mode.displayName)")
                                Spacer()
                                Text(conv.updatedAt.formatted(.relative(presentation: .named)))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            chatStorage.deleteConversation(id: conv.id)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var plansList: some View {
        if chatStorage.savedPlans.isEmpty {
            ContentUnavailableView(
                "No Saved Financial Goals",
                systemImage: "target",
                description: Text("Ask PocketTrack AI to build a savings or budget plan, then tap Save Goal.")
            )
        } else {
            List {
                ForEach(chatStorage.savedPlans) { plan in
                    AIPlanningCardView(
                        plan: plan,
                        isSaved: true,
                        onSavePlan: {},
                        onToggleStep: { stepID in
                            chatStorage.togglePlanStep(planID: plan.id, stepID: stepID)
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            chatStorage.deletePlan(id: plan.id)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}
