//
//  SidebarView.swift
//  Aranyak
//
//  ASK mode sidebar: "New Chat" plus persisted conversations grouped by
//  recency. Tap to open, long-press to export (as text) or delete. Slides in
//  from the left over a dimmed backdrop.
//

import SwiftUI
import SwiftData

struct SidebarView: View {
    var store: ChatStore
    var onNewChat: () -> Void
    var onSelect: (Conversation) -> Void

    @Query(sort: \Conversation.updatedAt, order: .reverse)
    private var conversations: [Conversation]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Aranyak")
                .font(.title3)
                .fontWeight(.bold)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 16)

            Button(action: onNewChat) {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 16, weight: .medium))
                    Text("New Chat")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Spacer()
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if conversations.isEmpty {
                emptyState
            } else {
                conversationList
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var conversationList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Conversation.grouped(conversations), id: \.group.id) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(section.group.rawValue.uppercased())
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .tracking(1)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 2)

                        ForEach(section.items) { conversation in
                            row(for: conversation)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func row(for conversation: Conversation) -> some View {
        let isActive = conversation.persistentModelID == store.activeID
        return Button {
            onSelect(conversation)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 14))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                Text(conversation.title)
                    .font(.subheadline)
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.12) : Color.clear)
                    .padding(.horizontal, 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let url = store.exportFileURL(for: conversation) {
                ShareLink(item: url, preview: SharePreview(conversation.title)) {
                    Label("Export as Text", systemImage: "square.and.arrow.up")
                }
            }
            Button(role: .destructive) {
                store.delete(conversation)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No conversations yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Ask a question to start one.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }
}
