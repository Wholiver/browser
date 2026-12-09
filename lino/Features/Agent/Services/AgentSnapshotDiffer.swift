import Foundation

enum AgentSnapshotDiffer {
    static let defaultMaxChars = 3500

    static func formatNode(_ node: AgentSnapshotNode) -> String {
        var roleToken = node.role
        if node.role == "inp", let type = node.type, type != "text" {
            roleToken = "inp[\(type)]"
        }

        var parts = [node.ref, roleToken]
        if !node.name.isEmpty {
            parts.append("\"\(escapeQuotes(node.name))\"")
        }
        if let value = node.value, !value.isEmpty {
            parts.append("=\"\(escapeQuotes(value))\"")
        }
        if node.checked == true {
            parts.append("checked")
        }
        if node.disabled {
            parts.append("disabled")
        }
        if node.expanded == true {
            parts.append("expanded")
        }
        if let href = node.href, !href.isEmpty {
            parts.append(href)
        }
        if let options = node.options, !options.isEmpty {
            parts.append("[\(options.joined(separator: ","))]")
        }
        return parts.joined(separator: " ")
    }

    static func formatFull(_ snapshot: AgentPageSnapshot, maxChars: Int? = nil) -> String {
        let budget = maxChars ?? defaultMaxChars
        var lines: [String] = []
        let cleanTitle = truncateTitle(snapshot.title, maxLen: 60)
        var header = "@tab \(snapshot.tabShortID) | \(cleanTitle) | \(snapshot.url) | y=\(snapshot.scrollY)/\(snapshot.scrollHeight)"
        if snapshot.width != 1280 || snapshot.height != 800 {
            header += " \(snapshot.width)x\(snapshot.height)"
        }
        lines.append(header)

        for node in snapshot.nodes {
            lines.append(formatNode(node))
        }

        if snapshot.belowFoldCount > 0 {
            lines.append("+\(snapshot.belowFoldCount) below fold")
        }

        let result = lines.joined(separator: "\n")
        if result.count > budget, budget > 64 {
            return String(result.prefix(budget - 16)) + "\n...[truncated]"
        }
        return result
    }

    static func formatDiff(
        previous: AgentPageSnapshot?,
        current: AgentPageSnapshot,
        headerPrefix: String? = nil,
        maxChars: Int? = nil
    ) -> String {
        let budget = maxChars ?? defaultMaxChars
        guard let previous else {
            let full = formatFull(current, maxChars: budget)
            if let headerPrefix {
                return "\(headerPrefix)\n\(full)"
            }
            return full
        }

        // URL changed -> return full compact snapshot automatically
        if previous.url != current.url {
            let full = formatFull(current, maxChars: budget)
            if let headerPrefix {
                return "\(headerPrefix) | url changed\n\(full)"
            }
            return full
        }

        let prevByRef = Dictionary(uniqueKeysWithValues: previous.nodes.map { ($0.ref, $0) })
        let currByRef = Dictionary(uniqueKeysWithValues: current.nodes.map { ($0.ref, $0) })

        var diffLines: [String] = []
        var changedCount = 0

        for node in current.nodes {
            if let old = prevByRef[node.ref] {
                if old.fingerprint != node.fingerprint {
                    changedCount += 1
                    diffLines.append("~\(formatChangedFields(old: old, new: node))")
                }
            } else {
                changedCount += 1
                diffLines.append("+\(formatNode(node))")
            }
        }

        for old in previous.nodes where currByRef[old.ref] == nil {
            changedCount += 1
            diffLines.append("-\(old.ref)")
        }

        let totalBase = max(previous.nodes.count, current.nodes.count, 1)
        if Double(changedCount) / Double(totalBase) > 0.5 {
            let full = formatFull(current, maxChars: budget)
            if let headerPrefix {
                return "\(headerPrefix) | major update\n\(full)"
            }
            return full
        }

        var outputLines: [String] = []
        if let headerPrefix {
            outputLines.append("\(headerPrefix) | url unchanged")
        } else {
            outputLines.append("@tab \(current.tabShortID) | diff")
        }

        if diffLines.isEmpty {
            outputLines.append("(no DOM changes)")
        } else {
            outputLines.append(contentsOf: diffLines)
        }

        let joined = outputLines.joined(separator: "\n")
        if joined.count > budget, budget > 64 {
            return String(joined.prefix(budget - 16)) + "\n...[truncated]"
        }
        return joined
    }

    private static func formatChangedFields(old: AgentSnapshotNode, new: AgentSnapshotNode) -> String {
        if old.role != new.role || old.name != new.name {
            return formatNode(new)
        }
        var changes: [String] = [new.ref]
        if old.value != new.value {
            changes.append("=\"\(escapeQuotes(new.value ?? ""))\"")
        }
        if old.checked != new.checked, let checked = new.checked {
            changes.append(checked ? "checked" : "unchecked")
        }
        if old.disabled != new.disabled {
            changes.append(new.disabled ? "disabled" : "enabled")
        }
        if old.expanded != new.expanded, let expanded = new.expanded {
            changes.append(expanded ? "expanded" : "collapsed")
        }
        if old.href != new.href, let href = new.href {
            changes.append(href)
        }
        if changes.count == 1 {
            return formatNode(new)
        }
        return changes.joined(separator: " ")
    }

    private static func truncateTitle(_ title: String, maxLen: Int) -> String {
        let clean = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if clean.count > maxLen {
            return String(clean.prefix(maxLen - 1)) + "…"
        }
        return clean
    }

    private static func escapeQuotes(_ str: String) -> String {
        str.replacingOccurrences(of: "\"", with: "\\\"")
    }
}
