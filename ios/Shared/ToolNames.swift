import Foundation

/// What people call the tools DSH runs, in the app and in its Live Activity.
enum ToolNames {
    static func title(_ name: String) -> String {
        switch name {
        case "bash", "shell", "exec": "Run command"
        case "read", "read_file": "Read file"
        case "write", "write_file": "Write file"
        case "edit", "edit_file", "multi_edit", "apply_patch", "str_replace": "Edit file"
        case "grep": "Search text"
        case "glob", "list", "ls": "Find files"
        case "web_search": "Search the web"
        case "web_fetch", "fetch": "Open web page"
        case "ask_user_question": "Asked you"
        case "todo_write", "todo": "Update to-dos"
        case "task", "agent", "subagent", "spawn_agent": "Start subagent"
        case "skill", "read_skill": "Use skill"
        default: name.replacing("mcp__", with: "").replacing("__", with: " · ").replacing("_", with: " ").localizedCapitalized
        }
    }

    static func symbol(_ name: String) -> String {
        switch name {
        case "bash", "shell", "exec": "terminal"
        case "read", "read_file": "doc.text"
        case "write", "write_file": "doc.badge.plus"
        case "edit", "edit_file", "multi_edit", "apply_patch", "str_replace": "pencil.line"
        case "grep", "glob", "list", "ls": "magnifyingglass"
        case "web_search", "web_fetch", "fetch": "globe"
        case "ask_user_question": "questionmark.bubble"
        case "todo_write", "todo": "checklist"
        case "task", "agent", "subagent", "spawn_agent": "person.2"
        case "skill", "read_skill": "wand.and.stars"
        default: name.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench.and.screwdriver"
        }
    }
}
