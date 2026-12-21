import SwiftUI

struct MentionsInboxView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("@ 提到我的").font(.headline)
                Text("\(store.unreadMentionCount) 条未读")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                Spacer()
                Button("全部已读") { Task { await store.markAllMentionsRead() } }
                    .disabled(store.unreadMentionCount == 0)
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            if store.mentions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "at").font(.system(size: 32)).foregroundStyle(.secondary)
                    Text("当前工作区还没有 @提到你的消息")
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
                            .accessibilityValue(item.unread ? "未读" : "已读")
                            .contextMenu {
                                Button(item.unread ? "标记为已读" : "标记为未读") {
                                    Task { await store.setMentionRead(item, read: item.unread) }
                                }
                                Button("复制话题链接") { store.copyMessageLink(item.root) }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}
