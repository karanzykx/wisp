// Sizes and usage. Symbolic links are never followed.

import Foundation
import CoreServices

enum Measure {
    /// Allocated size in KB, or nil when part of it cannot be read.
    static func kilobytes(_ path: String) -> Double? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        if (info.st_mode & S_IFMT) != S_IFDIR { return Double(info.st_blocks) / 2 }
        var blocks: Int64 = 0
        var unreadable = false
        var stack = [path]
        while let folder = stack.popLast() {
            guard let handle = opendir(folder) else { unreadable = true; continue }
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                let child = folder + "/" + name
                var s = stat()
                guard lstat(child, &s) == 0 else { unreadable = true; continue }
                if (s.st_mode & S_IFMT) == S_IFDIR { stack.append(child) }
                blocks += Int64(s.st_blocks)
            }
            closedir(handle)
        }
        return unreadable ? nil : Double(blocks) / 2
    }

    static func spotlight(_ path: String) -> (lastUsed: Date?, uses: Int?) {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return (nil, nil) }
        let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        let uses = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue
        return (date, uses)
    }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
