import Foundation

let vellumSkillPrompt = """
---
name: vellum-browser
description: Control Vellum Browser via `vellum-agent` (ultra-fast, low-token, Space-isolated). Trigger whenever the user asks to open, browse, click, fill, read, or automate web pages in Vellum.
---

# Vellum Browser (`vellum-agent`)
Use `~/.local/bin/vellum-agent` (or `vellum-agent` if in PATH).
1. **Space**: If a command returns `SPACE_REQUIRED` with a Space list, ask the user which Space to use, then run `vellum-agent space bind "<name>"`.
2. **Navigate + Snap in 1 call**: `vellum-agent open <url>` (or `goto <url>`) opens in fast lite mode and returns compact `@eN` refs immediately. Pass `--read` for articles, `--full` when images/fonts are required, or `--no-snap` to skip snapshot.
3. **Batch actions**: Combine multiple steps in one call: `vellum-agent batch '[{"op":"fill","ref":"e2","text":"..."},{"op":"click","ref":"e3"}]'` — returns only minimal incremental `diff` (`+`/`~`/`-`) with stable refs.
4. **Read text**: `vellum-agent read` returns clean Markdown without noisy URLs (use `--offset N` to paginate, `--links` to include URLs).
5. **Visual check**: Only use `vellum-agent shot` when visual layout truly matters (auto-loads full page resources).
"""

func parseFlags(_ args: [String]) -> (positional: [String], flags: [String: String], boolFlags: Set<String>) {
    var positional: [String] = []
    var flags: [String: String] = [:]
    var boolFlags: Set<String> = []
    let knownBoolFlags: Set<String> = [
        "all", "snap", "no-snap", "no-diff", "read", "lite", "full",
        "focus", "ephemeral", "persistent", "json", "stdin", "enable", "disable", "links"
    ]
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg.hasPrefix("--") {
            let key = String(arg.dropFirst(2))
            if knownBoolFlags.contains(key) {
                boolFlags.insert(key)
                i += 1
                continue
            }
            if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                flags[key] = args[i + 1]
                i += 2
                continue
            } else {
                boolFlags.insert(key)
                i += 1
                continue
            }
        }
        positional.append(arg)
        i += 1
    }
    return (positional, flags, boolFlags)
}

func runSetup() -> Never {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()

    // 1. Install CLI symlink to ~/.local/bin/vellum-agent
    let localBinDir = home.appendingPathComponent(".local/bin", isDirectory: true)
    let symlinkURL = localBinDir.appendingPathComponent("vellum-agent")
    do {
        try fm.createDirectory(at: localBinDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: symlinkURL.path) || (try? fm.destinationOfSymbolicLink(atPath: symlinkURL.path)) != nil {
            try fm.removeItem(at: symlinkURL)
        }
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: execURL)
    } catch {
        fputs("Failed to link CLI at \(symlinkURL.path): \(error.localizedDescription)\n", stderr)
        exit(1)
    }

    // 2. Install compact SKILL.md into universal ~/.agents/skills + detected agent client directories
    var skillTargets: [URL] = [
        home.appendingPathComponent(".agents/skills/vellum-browser/SKILL.md")
    ]
    let clientSkillDirs: [(detectDir: String, skillRelPath: String)] = [
        (".claude", ".claude/skills/vellum-browser/SKILL.md"),
        (".codex", ".codex/skills/vellum-browser/SKILL.md"),
        (".cursor", ".cursor/skills/vellum-browser/SKILL.md"),
        (".gemini/antigravity", ".gemini/antigravity/skills/vellum-browser/SKILL.md"),
        (".openclaw", ".openclaw/skills/vellum-browser/SKILL.md")
    ]
    for candidate in clientSkillDirs {
        let probe = home.appendingPathComponent(candidate.detectDir)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: probe.path, isDirectory: &isDir), isDir.boolValue {
            skillTargets.append(home.appendingPathComponent(candidate.skillRelPath))
        }
    }

    var installedSkills: [String] = []
    for target in skillTargets {
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (vellumSkillPrompt + "\n").write(to: target, atomically: true, encoding: .utf8)
            installedSkills.append(target.path.replacingOccurrences(of: home.path, with: "~"))
        } catch {
            // Non-fatal for secondary client directories
        }
    }

    // 3. Verify live connection to Vellum
    var statusLine = "connected to Vellum (ready to use immediately — no restart needed for CLI)"
    var exitCode: Int32 = 0
    do {
        let resp = try UDSClient.send(
            payload: ["method": "health", "params": ["client": "setup"]],
            autoLaunch: true
        )
        if (resp["ok"] as? Bool) != true {
            let msg = (resp["message"] as? String) ?? "Vellum returned an error."
            statusLine = "installed, but Vellum check failed: \(msg)"
            exitCode = 1
        }
    } catch {
        statusLine = "installed, but Vellum is not reachable yet (\(error.localizedDescription))"
        exitCode = 1
    }

    let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let inPath = pathEnv.split(separator: ":").contains { String($0) == localBinDir.path || String($0) == "~/.local/bin" }
    let cliHint = inPath ? "vellum-agent (~/.local/bin/vellum-agent)" : "~/.local/bin/vellum-agent"

    print("Vellum Browser Agent setup complete.")
    print("CLI: \(cliHint)")
    if !installedSkills.isEmpty {
        print("Skills: \(installedSkills.joined(separator: ", "))")
    }
    print("Status: \(statusLine)")
    exit(exitCode)
}

func runMCPStdioBridge() -> Never {
    let conn = PersistentUDSConnection()
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { continue }
        guard let data = trimmed.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            continue
        }
        let isNotification = req["id"] == nil
        do {
            if let resp = try conn.send(payload: req, expectResponse: !isNotification, autoLaunch: true),
               let out = try? JSONSerialization.data(withJSONObject: resp),
               let str = String(data: out, encoding: .utf8)
            {
                print(str)
                fflush(stdout)
            }
        } catch {
            guard !isNotification else { continue }
            let id = req["id"] ?? NSNull()
            let errObj: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32000, "message": error.localizedDescription]
            ]
            if let out = try? JSONSerialization.data(withJSONObject: errObj),
               let str = String(data: out, encoding: .utf8)
            {
                print(str)
                fflush(stdout)
            }
        }
    }
    conn.disconnect()
    exit(0)
}

func printUsage() {
    print("""
    vellum-agent — Ultra-fast, low-token CLI & MCP bridge for Vellum Browser
    Commands:
      setup                               Install CLI symlink, Agent Skills, and verify Vellum
      spaces                              List available Vellum Spaces
      space bind <name|id>                Bind session to a Space
      space create <name> [--ephemeral|--persistent]
                                          Create and bind a new Space
      tabs                                List tabs in bound Space
      open <url> [--full] [--read|--no-snap] [--wait ready|load|idle]
                                          Open tab silently in fast lite mode (returns snap by default)
      close [tab_id]                      Close tab
      switch <tab_id>                     Switch agent active tab
      focus [tab_id]                      Bring tab to foreground in Vellum (auto-loads full page)
      lite <on|off> [tab_id]              Toggle lite mode (block images/media/fonts)
      goto <url> [--read|--no-snap] [--wait ready|load|idle]
                                          Navigate current tab (returns snap by default)
      back | forward | reload             History navigation
      wait <ready|idle|load|selector|text> [arg]
                                          Wait for state
      snap [--all] [--scope <ref|css>] [--max-nodes N] [--max-chars N]
                                          Compact ref snapshot
      diff                                Incremental DOM diff since last snap
      read [--links] [--offset N] [--max-chars N]
                                          Clean Markdown page text
      shot [--out path] [--max-width N]   Compressed JPEG screenshot (auto-loads full page)
      click|hover|dblclick <ref>          Pointer action
      fill|type <ref> <text>              Text input
      press <key> [ref]                   Key press (e.g. Enter)
      select <ref> <value>                Select dropdown option
      scroll <up|down|ref>                Scroll page or element
      batch '<json>' | --stdin [--no-diff|--snap]
                                          Atomic multi-step actions + incremental diff
      eval '<js>'                         Evaluate JS in page context
      logs [--enable|--disable]           Console & network error logs
      mcp                                 Run stdio MCP server
      skill                               Print compact Agent SKILL.md
    Global flags: --space <name|id> --session <id> --tab <id> --json
    """)
}

func main() {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    guard let cmd = rawArgs.first else {
        printUsage()
        exit(0)
    }

    if cmd == "help" || cmd == "--help" || cmd == "-h" {
        printUsage()
        exit(0)
    }
    if cmd == "setup" || cmd == "install" {
        runSetup()
    }
    if cmd == "skill" {
        print(vellumSkillPrompt)
        exit(0)
    }
    if cmd == "mcp" {
        runMCPStdioBridge()
    }

    let parsed = parseFlags(Array(rawArgs.dropFirst()))
    let pos = parsed.positional
    let flags = parsed.flags
    let bools = parsed.boolFlags

    var params: [String: Any] = [
        "session_id": flags["session"] ?? UDSClient.defaultSessionID(),
        "client": "cli"
    ]
    if let space = flags["space"] { params["space"] = space }
    if let tab = flags["tab"] { params["tab_id"] = tab }
    if let maxCharsStr = flags["max-chars"], let maxChars = Int(maxCharsStr) {
        params["max_chars"] = maxChars
    }
    if let maxNodesStr = flags["max-nodes"], let maxNodes = Int(maxNodesStr) {
        params["max_nodes"] = maxNodes
    }
    if let waitMode = flags["wait"] {
        params["until"] = waitMode
    }

    let method: String
    switch cmd {
    case "spaces":
        method = "space.list"
    case "space":
        let sub = pos.first ?? "list"
        if sub == "bind", pos.count >= 2 {
            method = "space.bind"
            params["space"] = pos[1]
        } else if sub == "create" {
            method = "space.create"
            if pos.count >= 2 { params["name"] = pos[1] }
            params["ephemeral"] = bools.contains("ephemeral") && !bools.contains("persistent")
        } else {
            method = "space.list"
        }
    case "tabs":
        method = "tab.list"
    case "open":
        method = "tab.open"
        params["url"] = pos.first ?? "about:blank"
        if bools.contains("full") {
            params["full"] = true
            params["lite"] = false
        } else if bools.contains("lite") {
            params["lite"] = true
        }
        if bools.contains("focus") { params["focus"] = true }
        if bools.contains("read") { params["observe"] = "read" }
        else if bools.contains("no-snap") { params["observe"] = "none" }
        else { params["observe"] = "snap" }
    case "close":
        method = "tab.close"
        if let t = pos.first { params["tab_id"] = t }
    case "switch":
        method = "tab.switch"
        if let t = pos.first { params["tab_id"] = t }
    case "focus":
        method = "tab.focus"
        if let t = pos.first { params["tab_id"] = t }
    case "lite":
        method = "tab.lite"
        params["enabled"] = (pos.first ?? "on") != "off"
        if pos.count >= 2 { params["tab_id"] = pos[1] }
    case "goto":
        method = "nav.goto"
        params["url"] = pos.first ?? ""
        if bools.contains("full") { params["full"] = true }
        if bools.contains("read") { params["observe"] = "read" }
        else if bools.contains("no-snap") { params["observe"] = "none" }
        else { params["observe"] = "snap" }
    case "back":
        method = "nav.back"
    case "forward":
        method = "nav.forward"
    case "reload":
        method = "nav.reload"
    case "wait":
        method = "nav.wait"
        let until = pos.first ?? "idle"
        params["until"] = until
        if pos.count >= 2 {
            if until == "text" {
                params["text"] = pos[1]
            } else {
                params["selector"] = pos[1]
            }
        }
    case "snap":
        method = "observe.snap"
        if bools.contains("all") { params["viewport"] = false }
        if let scope = flags["scope"] { params["scope"] = scope }
    case "diff":
        method = "observe.diff"
    case "read":
        method = "observe.read"
        if bools.contains("links") { params["links"] = true }
        if let offsetStr = flags["offset"], let offset = Int(offsetStr) {
            params["offset"] = offset
        }
    case "shot":
        method = "observe.shot"
        if let out = flags["out"] { params["out"] = out }
        if let mw = flags["max-width"], let mwInt = Int(mw) { params["max_width"] = mwInt }
    case "logs":
        method = "observe.logs"
        if bools.contains("enable") { params["enable"] = true }
        else if bools.contains("disable") { params["enable"] = false }
    case "click", "dblclick", "hover":
        method = "act.batch"
        guard let target = pos.first else {
            fputs("Missing <ref> for \(cmd)\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": cmd]
        if target.hasPrefix("e") && Int(target.dropFirst()) != nil { step["ref"] = target }
        else { step["selector"] = target }
        params["steps"] = [step]
    case "fill", "type", "select":
        method = "act.batch"
        guard pos.count >= 2 else {
            fputs("Usage: vellum-agent \(cmd) <ref> <text>\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": cmd, "text": pos[1]]
        if cmd == "select" { step["value"] = pos[1] }
        let target = pos[0]
        if target.hasPrefix("e") && Int(target.dropFirst()) != nil { step["ref"] = target }
        else { step["selector"] = target }
        params["steps"] = [step]
    case "press":
        method = "act.batch"
        var step: [String: Any] = ["op": "press", "key": pos.first ?? "Enter"]
        if pos.count >= 2 { step["ref"] = pos[1] }
        params["steps"] = [step]
    case "scroll":
        method = "act.batch"
        let arg = pos.first ?? "down"
        var step: [String: Any] = ["op": "scroll"]
        if arg == "up" || arg == "down" { step["direction"] = arg }
        else if arg.hasPrefix("e") && Int(arg.dropFirst()) != nil { step["ref"] = arg }
        else { step["selector"] = arg }
        params["steps"] = [step]
    case "batch":
        method = "act.batch"
        let jsonStr: String
        if bools.contains("stdin") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            jsonStr = String(data: data, encoding: .utf8) ?? "[]"
        } else {
            jsonStr = pos.first ?? "[]"
        }
        guard let data = jsonStr.data(using: .utf8),
              let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            fputs("Invalid JSON steps array\n", stderr)
            exit(2)
        }
        params["steps"] = steps
        if bools.contains("no-diff") { params["return"] = "none" }
        else if bools.contains("snap") { params["return"] = "snap" }
    case "eval":
        method = "eval"
        params["expression"] = pos.first ?? ""
    default:
        fputs("Unknown command: \(cmd)\n", stderr)
        printUsage()
        exit(2)
    }

    do {
        let resp = try UDSClient.send(payload: ["method": method, "params": params], autoLaunch: true)
        if bools.contains("json") {
            let out = try JSONSerialization.data(withJSONObject: resp, options: [.prettyPrinted, .sortedKeys])
            print(String(data: out, encoding: .utf8) ?? "{}")
        } else if let ok = resp["ok"] as? Bool, ok {
            if let text = resp["text"] as? String {
                print(text)
            } else {
                print("ok")
            }
        } else {
            let code = resp["code"] as? String ?? "ERROR"
            let msg = resp["message"] as? String ?? "Failed"
            print("[\(code)] \(msg)")
            if let spaces = resp["spaces"] as? [[String: Any]] {
                for s in spaces {
                    let emoji = s["emoji"] as? String ?? ""
                    let name = s["name"] as? String ?? ""
                    let id = s["id"] as? String ?? ""
                    let tabs = s["tabs"] as? Int ?? 0
                    print("  \(emoji) \(name) (id=\(id), tabs=\(tabs))")
                }
            }
            exit(1)
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

main()
