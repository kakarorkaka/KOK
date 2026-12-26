//
//  SafeFileStore.swift
//  KoK
//
//  本机数据文件的安全读写：原子写 + 上一版备份 + 损坏自动恢复。
//
//  之前各 store 都是「直接写文件、读不到就当空」，一旦写到一半断电、
//  或者文件被外部改坏，用户的历史 / 对话就静默清空了。这里统一成：
//  - 写：先写临时文件再原子替换；覆盖前把旧文件留一份 `.bak`；
//  - 读：主文件读不出来（或调用方判定内容无效）时自动回退 `.bak`，
//    并把备份写回主文件，避免下次启动再次失败；
//  - 都不不行才返回 nil，调用方按「空数据」处理。
//
//  刻意用 struct：值类型没有 deinit，避开 Swift 6.3 isolated deinit 的释放崩溃。
//

import Foundation

struct SafeFileStore {
    let url: URL

    /// 上一版备份：`conversation.json` → `conversation.json.bak`
    var backupURL: URL { url.appendingPathExtension("bak") }

    private var directory: URL { url.deletingLastPathComponent() }

    // MARK: - 写

    /// 原子写入，并把被覆盖的旧版本留成 `.bak`。
    func write(_ data: Data) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temp, options: .atomic)

        if manager.fileExists(atPath: url.path) {
            // 备份上一版：主文件损坏时用它恢复。
            try? manager.removeItem(at: backupURL)
            try? manager.copyItem(at: url, to: backupURL)
            _ = try manager.replaceItemAt(url, withItemAt: temp)
            // replaceItemAt 成功时临时文件已被消费；个别系统版本会留下副本，顺手清掉。
            try? manager.removeItem(at: temp)
        } else {
            try manager.moveItem(at: temp, to: url)
        }
    }

    func remove() {
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        try? manager.removeItem(at: backupURL)
    }

    // MARK: - 读

    struct ReadResult {
        let data: Data?
        /// true 表示主文件读不出来、用 `.bak` 救回来的
        let recoveredFromBackup: Bool
    }

    /// 读主文件；失败或内容无效时回退备份并修复主文件。
    /// - Parameter isValid: 调用方的内容校验（例如「能解码成预期结构」）。
    func read(isValid: (Data) -> Bool = { !$0.isEmpty }) -> ReadResult {
        if let data = try? Data(contentsOf: url), isValid(data) {
            return ReadResult(data: data, recoveredFromBackup: false)
        }
        guard let backup = try? Data(contentsOf: backupURL), isValid(backup) else {
            return ReadResult(data: nil, recoveredFromBackup: false)
        }
        // 主文件坏了但备份是好的：把备份写回去，避免下次启动重复失败。
        try? backup.write(to: url, options: .atomic)
        return ReadResult(data: backup, recoveredFromBackup: true)
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}
