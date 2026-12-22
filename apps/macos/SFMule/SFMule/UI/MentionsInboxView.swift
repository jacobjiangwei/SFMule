import SwiftUI

struct MentionsInboxView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Your mentions").font(.headline)
                Text("Unread: \(store.unreadMentionCount)")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                Spacer()
                Button("All read") { Task { await store.markAllMentionsRead() } }
                    .disabled(store.unreadMentionCount == 0)
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            if store.mentions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "at").font(.system(size: 32)).foregroundStyle(.secondary)
                    Text("No mentions in this workspace yet")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.mentions) { item in
                            let author = store.members.first(where: { $0.id == item.message.authorID })
                            Button {
                                store.activeTab = .chat
                                Task {
                                    if store.selectedChannelID != item.root.channelID {
                                        await store.selectChannel(item.root.channelID)
                                    }
                                    await store.openThread(item.root, focusing: item.message.id)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text("#\(item.channelName) · \(author?.displayName ?? "Agent")")
                                            .font(InterfaceTypography.secondary.weight(.semibold))
                                            .foregroundStyle(item.unread ? Color.cyan : Color.secondary)
                                        if item.unread {
                                            Circle().fill(Color.red).frame(width: 7, height: 7)
                                        }
                                        Spacer()
                                        Text(item.message.createdAt, format: .dateTime.month().day().hour().minute())
                                            .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                                    }
                                    Text(item.message.body)
                                        .font(item.unread ? InterfaceTypography.primary.weight(.semibold) : InterfaceTypography.primary)
                                        .foregroundStyle(item.unread ? Color.primary : Color.secondary)
                                        .lineLimit(3).multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                            }
                            .buttonStyle(InteractiveRowStyle(baseOpacity: item.unread ? 0.08 : 0.04, cornerRadius: 8))
                            .accessibilityValue(item.unread ? "Unread" : "Read")
                            .contextMenu {
                                Button(item.unread ? "Mark as read" : "Mark as unread") {
                                    Task { await store.setMentionRead(item, read: item.unread) }
                                }
                                Button("Copy thread link") { store.copyMessageLink(item.root) }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}
