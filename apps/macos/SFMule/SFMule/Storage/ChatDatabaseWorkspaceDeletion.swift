import Foundation
import SQLite3

extension ChatDatabase {
    func deleteWorkspace(id: String) throws {
        try sql.exec("BEGIN IMMEDIATE")
        var original: URL?
        var trashed: NSURL?
        let event: StoredEvent
        do {
            guard let workspace = try listWorkspaces().first(where: { $0.id == id }) else {
                throw StoreError.notFound("工作区不存在")
            }
            original = try managedDirectory(for: workspace)
            for query in ["DELETE FROM events WHERE workspaceID = ?", "DELETE FROM workspaces WHERE id = ?"] {
                let stmt = try sql.prepare(query)
                defer { sqlite3_finalize(stmt) }
                SQLValue.bindText(stmt, 1, id)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            }
            event = try insertEvent(workspaceID: nil, type: "workspace.deleted", payloadJSON: SQLValue.encodeJSON(["workspaceId": id]))
            if let original {
                try FileManager.default.trashItem(at: original, resultingItemURL: &trashed)
            }
            try sql.exec("COMMIT")
        } catch {
            let deletionError = error
            do {
                if sqlite3_get_autocommit(sql.db) == 0 { try sql.exec("ROLLBACK") }
                if let original, let trashed {
                    try FileManager.default.moveItem(at: trashed as URL, to: original)
                }
            } catch {
                throw StoreError.invalid("删除失败：\(deletionError.localizedDescription)；恢复失败：\(error.localizedDescription)")
            }
            throw deletionError
        }
        publishEvent(event)
    }

    private func managedDirectory(for workspace: Workspace) throws -> URL? {
        let id = workspace.id
        guard id.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_-]*/) != nil else {
            throw StoreError.invalid("工作区标识无效，未删除文件")
        }
        let root = paths.workspaceRoot(id).standardizedFileURL
        let stored = URL(fileURLWithPath: workspace.rootPath, isDirectory: true).standardizedFileURL
        let managedParent = paths.baseURL.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("workspaces", isDirectory: true)
        guard stored.path == root.path,
              root.deletingLastPathComponent().resolvingSymlinksInPath().path == managedParent.path else {
            throw StoreError.invalid("工作区目录不在 SFMule 管理范围内，未删除文件")
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              root.resolvingSymlinksInPath().path == managedParent.appendingPathComponent(id).path else {
            throw StoreError.invalid("工作区路径不是受管目录，未删除文件")
        }
        return root
    }
}
