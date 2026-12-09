import Foundation

@MainActor
final class AgentMCPHandler {
    static let shared = AgentMCPHandler()

    private init() {}

    func handleJSONRPC(_ request: [String: Any]) async -> [String: Any]? {
        let id = request["id"]
        guard let method = request["method"] as? String else {
            return makeError(id: id, code: -32600, message: "Invalid Request")
        }

        if method == "notifications/initialized" || method == "notifications/cancelled" {
            return nil
        }

        switch method {
        case "initialize":
            return makeResult(id: id, result: [
                "protocolVersion": "2025-03-26",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "lino-browser", "version": "1.0.0"]
            ])

        case "ping":
            return makeResult(id: id, result: [:])

        case "tools/list":
            return makeResult(id: id, result: ["tools": Self.toolDefinitions])

        case "tools/call":
            guard let params = request["params"] as? [String: Any],
                  let toolName = params["name"] as? String
            else {
                return makeError(id: id, code: -32602, message: "Missing tool name")
            }
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let result = await executeTool(name: toolName, arguments: args)
            return makeResult(id: id, result: result)

        default:
            return makeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func executeTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        var rpcMethod = ""
        var params = arguments

        switch name {
        case "lino_space":
            let action = (arguments["action"] as? String) ?? "list"
            rpcMethod = "space.\(action)"
        case "lino_tab":
            let action = (arguments["action"] as? String) ?? "list"
            rpcMethod = "tab.\(action)"
        case "lino_nav":
            let action = (arguments["action"] as? String) ?? "goto"
            rpcMethod = "nav.\(action)"
        case "lino_observe":
            let mode = (arguments["mode"] as? String) ?? "snap"
            rpcMethod = "observe.\(mode)"
        case "lino_act":
            rpcMethod = "act.batch"
        case "lino_eval":
            rpcMethod = "eval"
        default:
            return [
                "isError": true,
                "content": [["type": "text", "text": "Unknown tool: \(name)"]]
            ]
        }

        if params["client"] == nil {
            params["client"] = "mcp"
        }

        let response = await AgentBrowserCoordinator.shared.handleRPC(method: rpcMethod, params: params)
        let ok = (response["ok"] as? Bool) ?? false

        if !ok {
            let code = (response["code"] as? String) ?? "ERROR"
            let message = (response["message"] as? String) ?? "Unknown error"
            var text = "[\(code)] \(message)"
            if let spaces = response["spaces"] as? [[String: Any]], !spaces.isEmpty {
                let spaceLines = spaces.map { s in
                    let emoji = s["emoji"] as? String ?? ""
                    let sname = s["name"] as? String ?? ""
                    let sid = s["id"] as? String ?? ""
                    let tabs = s["tabs"] as? Int ?? 0
                    return "- \(emoji) \(sname) (id: \(sid), tabs: \(tabs))"
                }.joined(separator: "\n")
                text += "\nAvailable Spaces:\n\(spaceLines)"
            } else if let extra = response["text"] as? String, !extra.isEmpty {
                text = extra
            }
            return [
                "isError": true,
                "content": [["type": "text", "text": text]]
            ]
        }

        if let base64 = response["base64"] as? String,
           let mime = response["mime"] as? String
        {
            let summary = (response["text"] as? String) ?? "Screenshot captured"
            return [
                "content": [
                    ["type": "text", "text": summary],
                    ["type": "image", "data": base64, "mimeType": mime]
                ]
            ]
        }

        let text = (response["text"] as? String) ?? "ok"
        return [
            "content": [["type": "text", "text": text]]
        ]
    }

    private func makeResult(id: Any?, result: Any) -> [String: Any] {
        var dict: [String: Any] = ["jsonrpc": "2.0", "result": result]
        dict["id"] = id ?? NSNull()
        return dict
    }

    private func makeError(id: Any?, code: Int, message: String) -> [String: Any] {
        var dict: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message]
        ]
        dict["id"] = id ?? NSNull()
        return dict
    }

    // Ultra-compact 6-tool surface (~520 tokens total)
    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "lino_space",
            "description": "List, bind, or create Spaces (isolated cookies/proxy). Call when SPACE_REQUIRED.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["list", "bind", "create"]],
                    "space": ["type": "string"],
                    "name": ["type": "string"],
                    "emoji": ["type": "string"],
                    "ephemeral": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "lino_tab",
            "description": "Manage tabs in bound Space. open loads full page + snap by default; set lite=true to block images/media.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["list", "open", "close", "switch", "focus", "lite"]],
                    "tab_id": ["type": "string"],
                    "url": ["type": "string"],
                    "full": ["type": "boolean"],
                    "lite": ["type": "boolean"],
                    "enabled": ["type": "boolean"],
                    "until": ["type": "string", "enum": ["ready", "load", "idle"]],
                    "observe": ["type": "string", "enum": ["snap", "read", "none"]],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "lino_nav",
            "description": "Navigate or wait; returns compact snap by default.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["goto", "back", "forward", "reload", "wait"]],
                    "url": ["type": "string"],
                    "until": ["type": "string", "enum": ["ready", "load", "idle", "selector", "text"]],
                    "selector": ["type": "string"],
                    "text": ["type": "string"],
                    "observe": ["type": "string", "enum": ["snap", "read", "none"]],
                    "tab_id": ["type": "string"],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "lino_observe",
            "description": "Observe page: snap (stable refs), diff, read (paginated Markdown), shot (auto full-res JPEG), or logs.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "mode": ["type": "string", "enum": ["snap", "diff", "read", "shot", "logs"]],
                    "viewport": ["type": "boolean"],
                    "scope": ["type": "string"],
                    "max_nodes": ["type": "integer"],
                    "max_chars": ["type": "integer"],
                    "offset": ["type": "integer"],
                    "links": ["type": "boolean"],
                    "enable": ["type": "boolean"],
                    "tab_id": ["type": "string"],
                    "session_id": ["type": "string"]
                ],
                "required": ["mode"]
            ]
        ],
        [
            "name": "lino_act",
            "description": "Run steps atomically in-page and return minimal stable-ref diff in 1 round-trip.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "steps": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "op": ["type": "string", "enum": ["click", "dblclick", "fill", "type", "press", "select", "check", "hover", "scroll", "wait"]],
                                "ref": ["type": "string"],
                                "selector": ["type": "string"],
                                "text": ["type": "string"],
                                "key": ["type": "string"],
                                "value": ["type": "string"],
                                "until": ["type": "string"],
                                "timeout_ms": ["type": "integer"]
                            ],
                            "required": ["op"]
                        ]
                    ],
                    "return": ["type": "string", "enum": ["diff", "snap", "none"]],
                    "tab_id": ["type": "string"],
                    "session_id": ["type": "string"]
                ],
                "required": ["steps"]
            ]
        ],
        [
            "name": "lino_eval",
            "description": "Evaluate JS expression in page context.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "expression": ["type": "string"],
                    "max_chars": ["type": "integer"],
                    "tab_id": ["type": "string"],
                    "session_id": ["type": "string"]
                ],
                "required": ["expression"]
            ]
        ]
    ]
}
