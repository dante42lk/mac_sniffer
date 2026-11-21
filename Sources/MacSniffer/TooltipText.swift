import Foundation
import SnifferCore

/// How long ago `timestamp` was (or how far ahead it lies) relative to `now`, both seconds since 1970; 0 means the
/// time is unknown. Ported from the Windows `FormatAge`: two adjacent units, dropping a zero remainder.
func relativeAge(_ timestamp: Double, now: Double) -> String {
    guard timestamp > 0 else { return "Unavailable" }
    let difference = now - timestamp
    let total = Int(abs(difference))   // whole seconds, like TimeSpan's components
    guard total >= 1 else { return "just now" }
    let days = total / 86_400, hours = total / 3600 % 24, minutes = total / 60 % 60, seconds = total % 60

    func unit(_ count: Int, _ name: String) -> String { "\(count) \(name)\(count == 1 ? "" : "s")" }
    func units(_ count: Int, _ name: String, _ remainder: Int, _ next: String) -> String {
        unit(count, name) + (remainder > 0 ? " " + unit(remainder, next) : "")
    }
    let text: String
    if days >= 365 { text = units(days / 365, "year", days % 365, "day") }
    else if days > 0 { text = units(days, "day", hours, "hour") }
    else if hours > 0 { text = units(hours, "hour", minutes, "minute") }
    else if minutes > 0 { text = units(minutes, "minute", seconds, "second") }
    else { text = unit(seconds, "second") }
    return difference < 0 ? "in " + text : text + " ago"
}

/// The tooltip's lines: path, size, optional unreadable notes, a blank line, then the three times.
func tooltipLines(for node: FileNode, now: Double) -> [String] {
    var lines = [node.path,
                 node.isDirectory ? "\(formatBytes(node.size)) — \(node.fileCount) files" : formatBytes(node.size)]
    if node.isDirectory && node.isUnreadable {
        lines.append("Can\u{2019}t be read without permission")
    } else if node.isDirectory && node.unreadableCount > 0 {
        lines.append("\(node.unreadableCount) unreadable")
    }
    lines.append("")
    lines.append("Created: \(relativeAge(node.created, now: now))")
    lines.append("Modified: \(relativeAge(node.modified, now: now))")
    lines.append("Accessed: \(relativeAge(node.accessed, now: now))")
    return lines
}

/// Ancestors (itself included) of the directory at the absolute `path`, as far as the tree has it; empty when
/// the path is empty or outside `root`. Marks the folders a running scan is currently working in.
func activeBranchIdentities(root: FileNode, path: String) -> Set<ObjectIdentifier> {
    var path = path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    let rootPath = root.name
    guard !path.isEmpty else { return [] }
    var branch: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
    if path == rootPath { return branch }
    let prefix = rootPath == "/" ? "/" : rootPath + "/"
    guard path.hasPrefix(prefix) else { return [] }
    var node = root
    for name in path.dropFirst(prefix.count).split(separator: "/") {
        guard let child = node.children.first(where: { $0.name == name }) else { break }
        branch.insert(ObjectIdentifier(child))
        node = child
    }
    return branch
}
