import AppKit
import SwiftUI

struct AppLogsView: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [AppLogLine] = []
    @State private var filterScope = "all"

    private var filtered: [AppLogLine] {
        filterScope == "all" ? lines : lines.filter { $0.scope == filterScope || $0.level == filterScope }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("SFMule logs", systemImage: "terminal")
                    .font(.headline)
                Picker("", selection: $filterScope) {
                    Text("All (\(lines.count))").tag("all")
                    Text("Git").tag("git")
                    Text("Server").tag("server")
                    Text("Agent").tag("agent")
                    Text("Errors").tag("error")
                }
                .pickerStyle(.segmented)
                .frame(width: 310)
                Spacer()
                Button("Copy all") {
                    let text = filtered.map { "[\($0.timestamp.ISO8601Format())] [\($0.level)] [\($0.scope)] \($0.message)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }.buttonStyle(.bordered).controlSize(.small)
                Button("Finder") { store.revealInFinder(store.appLog.fileURL.path) }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("Clear") {
                    Task { await store.appLog.clear(); lines = [] }
                }.buttonStyle(.bordered).controlSize(.small)
                Button("Close") { dismiss() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(14)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if filtered.isEmpty {
                            Text("No matching log entries. Log file: \(store.appLog.fileURL.path)")
                                .font(InterfaceTypography.code).foregroundStyle(.secondary).padding(16)
                        }
                        ForEach(filtered) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Text(item.timestamp, format: .dateTime.hour().minute().second())
                                    .font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                                Text(item.scope)
                                    .font(InterfaceTypography.metadata.monospaced())
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(levelColor(item.level).opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(levelColor(item.level))
                                Text(item.message)
                                    .font(InterfaceTypography.code)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(item.id)
                        }
                    }
                    .padding(12)
                }
                .background(Color.black.opacity(0.35))
                .onChange(of: filtered.last?.id) { _, lastID in
                    if let lastID { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
        }
        .frame(width: 780, height: 500)
        .preferredColorScheme(.dark)
        .task {
            lines = await store.appLog.snapshot()
            let stream = await store.appLog.subscribe()
            for await line in stream {
                lines.append(line)
                if lines.count > 600 { lines.removeFirst(lines.count - 600) }
            }
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .orange
        case "debug": return .gray
        default: return .cyan
        }
    }
}
