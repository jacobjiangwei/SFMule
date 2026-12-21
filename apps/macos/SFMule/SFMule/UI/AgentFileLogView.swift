import AppKit
import SwiftUI

struct AgentSessionLogView: View {
    let store: AppStore
    let workspaceID: String
    let agentID: String
    let sessionID: String?
    let sessionStatus: AgentSessionStatus?

    private static let pageLimit = 160
    private static let maxLiveEntries = 300
    private static let maxLiveTurns = 12

    @State private var entries: [AgentLogRecord] = []
    @State private var timeline = CopilotTimelineState()
    @State private var nextOffset: UInt64 = 0
    @State private var hasMore = false
    @State private var loadingOlder = false
    @State private var totalBytes: UInt64 = 0
    @State private var viewMode: String = "timeline"
    @State private var expanded: Set<String> = []
    @State private var turnToggleOverrides: [String: Bool] = [:]
    @State private var autoScroll = true
    @State private var liveCount = 0
    @State private var errorMessage: String?
    @State private var confirmClear = false
    @State private var observationID = UUID()
    @State private var pendingLiveCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if pendingLiveCount > 0 {
                Button("\(pendingLiveCount) 条新日志 · 回到最新") { autoScroll = true }
                    .font(.caption).buttonStyle(.borderless)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    logDisplayPicker
                    logSummary
                    Spacer(minLength: 10)
                    logActions
                }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) {
                    logDisplayPicker
                    logSummary
                    logActions
                }
            }

            if viewMode == "timeline" {
                timelineFeed
            } else {
                rawFeed
            }
        }
        .confirmationDialog("只清空当前选择的 Session 日志？会话本身和其他日志不变。", isPresented: $confirmClear) {
            Button("清空当前日志", role: .destructive) { Task { await clearLog() } }
        }
        .task(id: observationID) {
          do {
            let (page, stream) = try await store.logStore.observe(
                workspaceID: workspaceID, agentID: agentID, sessionID: sessionID, limit: Self.pageLimit
            )
            entries = page.entries
            timeline.rebuild(from: page.entries)
            timeline.reconcile(status: sessionStatus)
            nextOffset = page.nextEndOffset
            hasMore = page.hasMore
            totalBytes = page.totalBytes
            turnToggleOverrides = [:]
            pendingLiveCount = 0
            for await rec in stream {
                guard !Task.isCancelled else { return }
                guard rec.sessionID == sessionID else { continue }
                guard autoScroll else { pendingLiveCount += 1; continue }
                entries.append(rec)
                timeline.append(rec)
                liveCount += 1
                if autoScroll && entries.count > Self.maxLiveEntries {
                    entries.removeFirst(entries.count - Self.maxLiveEntries)
                    timeline.trimOldestTurns(maxTurns: Self.maxLiveTurns)
                    timeline.trimOldestContent(maxItems: Self.maxLiveEntries)
                    nextOffset = entries.first?.fileOffset ?? nextOffset
                    hasMore = nextOffset > 0
                }
                let url = try await store.logStore.logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                if let bytes = (attrs[.size] as? NSNumber)?.uint64Value {
                    totalBytes = bytes
                }
            }
          } catch { errorMessage = "日志读取失败：\(error.localizedDescription)" }
        }
        .onChange(of: sessionStatus) { _, status in timeline.reconcile(status: status) }
        .onChange(of: autoScroll) { _, enabled in
            if enabled { observationID = UUID() }
        }
    }

    private var logDisplayPicker: some View {
        Picker("日志视图", selection: $viewMode) {
            Text("时间线").tag("timeline")
            Text("原始日志").tag("raw")
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
    }

    private var logSummary: some View {
        Text("\(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)) · \(timeline.turns.count) 回合 · \(entries.count) 条")
            .font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            .help("本地日志大小、当前窗口中的回合和条目数量")
    }

    private var logActions: some View {
        HStack(spacing: 8) {
            Toggle("自动滚动", isOn: $autoScroll).toggleStyle(.checkbox).font(InterfaceTypography.secondary)
            Button("Finder") {
                Task {
                    do {
                        let url = try await store.logStore.logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID)
                        store.revealInFinder(url.path)
                    } catch { errorMessage = error.localizedDescription }
                }
            }
            Button("清空") { confirmClear = true }
                .disabled(sessionStatus == .running)
        }.buttonStyle(.bordered).fixedSize()
    }

    private var timelineFeed: some View {
        ScrollViewReader { proxy in
            List {
                if hasMore {
                    HStack {
                        Spacer()
                        if loadingOlder {
                            ProgressView().controlSize(.small)
                            Text("正在按字节偏移读取更早日志…").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("载入更早日志（偏移 \(nextOffset) B）") { Task { await loadOlder() } }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .onAppear {
                        // Automatically load previous file chunk when user scrolls up to the top sentinel.
                        if !autoScroll { Task { await loadOlder() } }
                    }
                }
                if timeline.turns.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles").font(.title2).foregroundStyle(.secondary)
                        Text("暂无操作轨迹。在频道 @ 该 Agent 后，这里会像 GitHub Copilot App 一样逐回合展示它的思考、文件读写、命令执行、入参/结果与最终回复。")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 44)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                ForEach(Array(timeline.turns.enumerated()), id: \.element.id) { idx, turn in
                    turnView(turn, isLatest: idx == timeline.turns.count - 1)
                        .id(turn.id)
                        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                Color.clear.frame(height: 1)
                    .id("timeline-bottom")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
            .onChange(of: liveCount) { _, _ in
                if autoScroll { proxy.scrollTo("timeline-bottom", anchor: .bottom) }
            }
        }
    }

    private func turnView(_ turn: CopilotTurnSection, isLatest: Bool) -> some View {
        let isOpen = turnToggleOverrides[turn.id] ?? isLatest
        let durMs = max(0, Int(turn.endedAt.timeIntervalSince(turn.startedAt) * 1000))
        return VStack(alignment: .leading, spacing: 10) {
            if let body = turn.promptBody, !body.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label(turn.promptTitle ?? "触发消息", systemImage: "person.circle.fill")
                            .font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.cyan)
                        Spacer()
                        Text(turn.startedAt, format: .dateTime.hour().minute().second())
                            .font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(body).font(InterfaceTypography.primary).lineLimit(4)
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }

            Button {
                turnToggleOverrides[turn.id] = !isOpen
            } label: {
                HStack(spacing: 6) {
                    if turn.running && isLatest {
                        ProgressView().controlSize(.mini)
                        Text("执行中 · 已完成 \(turn.stepCount) 步")
                    } else {
                        Image(systemName: turn.failed ? "xmark.circle.fill" : (turn.stopped || turn.interrupted ? "stop.circle" : "checkmark.circle.fill"))
                            .foregroundStyle(turn.failed ? .red : (turn.stopped || turn.interrupted ? .secondary : .green)).font(.caption)
                        Text("\(turn.failed ? "失败" : (turn.stopped ? "已停止" : (turn.interrupted ? "已中断／未核实成功" : "完成"))) · \(turn.stepCount) 步 · \(CopilotTimelineBuilder.formatDuration(durMs))")
                    }
                    if turn.totalTokens > 0 {
                        Text("· \(UsageFormat.tokens(turn.totalTokens)) tokens").foregroundStyle(.secondary)
                    }
                    if turn.totalCredits > 0 {
                        Text("· \(UsageFormat.credits(turn.totalCredits)) credits").foregroundStyle(.orange)
                    }
                    Spacer()
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                .font(InterfaceTypography.secondary.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(InteractiveRowStyle(baseOpacity: 0.06, cornerRadius: 8))

            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(turn.items) { item in itemView(item) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 2).padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: CopilotTimelineItem) -> some View {
        switch item {
        case .thinking(let id, let title, let text, let ts):
            let open = expanded.contains(id)
            VStack(alignment: .leading, spacing: 6) {
                Button { toggle(id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain").font(.caption).foregroundStyle(.purple)
                        Text(title).font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                        Spacer()
                        Text(ts, format: .dateTime.hour().minute().second()).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                }.buttonStyle(InteractiveRowStyle())
                if open {
                    Text(text).font(InterfaceTypography.primary).foregroundStyle(.white.opacity(0.85)).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))

        case .tool(let card):
            toolCardView(card)

        case .toolGroup(let id, let summary, let tools, let ts):
            let hasActiveOrError = tools.contains(where: { $0.status != "done" })
            let open = expanded.contains(id) || hasActiveOrError
            VStack(alignment: .leading, spacing: 6) {
                Button { toggle(id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver.fill").font(.caption).foregroundStyle(.cyan)
                        Text(summary).font(InterfaceTypography.secondary.weight(.semibold))
                        if tools.contains(where: { $0.status == "running" }) {
                            ProgressView().controlSize(.mini)
                        } else if tools.contains(where: { $0.status == "error" }) {
                            Text("含失败").font(InterfaceTypography.metadata).foregroundStyle(.red)
                        } else {
                            Image(systemName: "checkmark").font(.caption2).foregroundStyle(.green)
                        }
                        Spacer()
                        Text(ts, format: .dateTime.hour().minute().second()).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                }.buttonStyle(InteractiveRowStyle())
                if open {
                    VStack(spacing: 5) {
                        ForEach(tools) { t in toolCardView(t) }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

        case .prose(_, let text, let ts, let isFinal):
            VStack(alignment: .leading, spacing: 4) {
                if isFinal {
                    HStack {
                        Label("最终回复", systemImage: "bubble.left.fill").font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.green)
                        Spacer()
                        Text(ts, format: .dateTime.hour().minute().second()).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                    }
                }
                MarkdownBodyView(text: text)
            }
            .padding(10)
            .background(isFinal ? Color.green.opacity(0.07) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isFinal ? Color.green.opacity(0.25) : Color.clear))

        case .notice(let id, let level, _, let title, let detail, let ts):
            let open = expanded.contains(id)
            VStack(alignment: .leading, spacing: 4) {
                Button { if detail != nil { toggle(id) } } label: {
                    HStack {
                        Image(systemName: level == "error" ? "xmark.octagon.fill" : "arrow.clockwise.circle.fill")
                            .foregroundStyle(level == "error" ? .red : .orange)
                        Text(title).font(InterfaceTypography.secondary.weight(.medium)).lineLimit(2)
                        Spacer()
                        Text(ts, format: .dateTime.hour().minute().second()).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(InteractiveRowStyle())
                .disabled(detail == nil)
                if open, let detail {
                    Text(detail).font(InterfaceTypography.code).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(8)
            .background((level == "error" ? Color.red : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func toolCardView(_ card: CopilotToolCard) -> some View {
        let hasDetails = card.inputText != nil || card.outputText != nil
        let open = expanded.contains(card.id) || card.status == "error"
        return VStack(alignment: .leading, spacing: 6) {
            Button { if hasDetails { toggle(card.id) } } label: {
                HStack(spacing: 7) {
                    Image(systemName: card.icon).font(.caption).foregroundStyle(.cyan).frame(width: 14)
                    Text(card.title).font(InterfaceTypography.secondary.weight(.medium)).lineLimit(1)
                    if let sub = card.subtitle {
                        Text(sub).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if card.status == "running" {
                        ProgressView().controlSize(.mini)
                    } else if card.status == "done" {
                        Text("✓ \(card.durationMs.map(CopilotTimelineBuilder.formatDuration) ?? "完成")")
                            .font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.green)
                    } else {
                        Text("✕ 失败").font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.red)
                    }
                    if hasDetails {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(InteractiveRowStyle())
            .disabled(!hasDetails)

            if open && hasDetails {
                VStack(alignment: .leading, spacing: 6) {
                    if let inp = card.inputText {
                        Text("入参").font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            Text(inp).font(InterfaceTypography.code).textSelection(.enabled)
                        }
                        .padding(6).background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 5))
                    }
                    if let out = card.outputText {
                        Text("输出").font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.secondary)
                        ScrollView {
                            Text(out).font(InterfaceTypography.code).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        .padding(6).background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(card.status == "error" ? Color.red.opacity(0.45) : Color.white.opacity(0.07)))
    }

    private var rawFeed: some View {
        List {
            if hasMore {
                HStack {
                    Spacer()
                    Button(loadingOlder ? "加载中…" : "按字节偏移载入更早 Raw") { Task { await loadOlder() } }
                        .buttonStyle(.bordered).controlSize(.small).disabled(loadingOlder)
                    Spacer()
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            ForEach(entries) { entry in
                let key = "raw-\(entry.id)"
                let open = expanded.contains(key)
                VStack(alignment: .leading, spacing: 4) {
                    Button { toggle(key) } label: {
                        HStack(spacing: 8) {
                            Text(entry.timestamp, format: .dateTime.hour().minute().second()).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                            Text(entry.eventType).font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.cyan)
                            Text(entry.summary).font(InterfaceTypography.code).lineLimit(1)
                            Spacer()
                            if entry.detail != nil { Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2) }
                        }
                    }
                    .buttonStyle(InteractiveRowStyle())
                    .disabled(entry.detail == nil)
                    if open, let det = entry.detail {
                        Text(det).font(InterfaceTypography.code).foregroundStyle(.secondary).textSelection(.enabled)
                            .padding(6).background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func loadOlder() async {
        guard hasMore, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
      do {
        let page = try await store.logStore.readTail(workspaceID: workspaceID, agentID: agentID,
                                                    sessionID: sessionID, beforeOffset: nextOffset, limit: Self.pageLimit)
        guard !Task.isCancelled else { return }
        if !page.entries.isEmpty {
            entries = page.entries + entries
            timeline.rebuild(from: entries)
            timeline.reconcile(status: sessionStatus)
        }
        nextOffset = page.nextEndOffset
        hasMore = page.hasMore
        totalBytes = page.totalBytes
      } catch { errorMessage = "读取历史日志失败：\(error.localizedDescription)" }
    }

    private func clearLog() async {
        do {
            try await store.logStore.clear(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID)
            entries = []; timeline = CopilotTimelineState()
            hasMore = false; totalBytes = 0; nextOffset = 0; turnToggleOverrides = [:]
            errorMessage = nil
        } catch { errorMessage = "清空失败：\(error.localizedDescription)" }
    }
}
