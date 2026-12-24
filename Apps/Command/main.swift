import Darwin
import Foundation

func writeLine(_ text: String, to destination: FileHandle = .standardError) throws {
    try destination.write(contentsOf: Data((text + "\n").utf8))
}

func perform(_ options: Options) throws -> CommandReply {
    let helper = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bundle = Bundle(url: app)
    let home = FileManager.default.homeDirectoryForCurrentUser
    let message: String
    switch options.name {
    case "help": message = options.help
    case "--version": message = "oriv " + (bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")
    case "skill":
        if options.argument == nil { message = CommandFiles.skill }
        else {
            try CommandFiles.installSkill(home: home)
            message = "Installed the oriv skill for Claude Code and Codex."
        }
    case "install":
        guard geteuid() != 0 else { throw CommandProblem("Install oriv as your own user without sudo.", .denied) }
        message = try CommandFiles.install(helper: helper, home: home, to: options.path, path: ProcessInfo.processInfo.environment["PATH"] ?? "")
    default:
        guard let identifier = bundle?.bundleIdentifier, app.pathExtension == "app" else { throw Transport.unavailable }
        let fd = try Transport.connect(app: app, identifier: identifier, launch: options.page != nil && options.name != "status")
        defer { close(fd) }
        let caller = AgentCaller.discover()
        if caller == nil && options.page != nil { throw CommandProblem("Can’t identify the program asking Oriv.", .denied) }
        try Transport.send(AgentHello(caller: caller, command: options.page), to: fd)
        if options.name == "mcp" {
            try Transport.bridge(fd)
            return CommandReply(code: .ok, text: "")
        }
        let reply = try Transport.response(fd) { try? writeLine(terminalText($0)) }
        guard let picture = reply.picture, reply.code == .ok, options.name == "picture" else { return reply }
        message = try CommandFiles.picture(picture, output: options.path)
    }
    return CommandReply(code: .ok, text: message)
}

signal(SIGPIPE, SIG_IGN)
signal(SIGINT, SIG_DFL)
let arguments = Array(CommandLine.arguments.dropFirst())
var json = arguments.prefix(while: { $0 != "--" }).contains("--json")
var skill = false
let result: CommandReply
do {
    let options = try Options(arguments)
    json = options.json
    skill = options.name == "skill" && options.argument == nil
    result = try perform(options)
} catch let problem as CommandProblem {
    result = CommandReply(code: problem.code, text: problem.message)
} catch {
    result = CommandReply(code: .failed, text: error.localizedDescription)
}
do {
    if json {
        let data = try JSONSerialization.data(withJSONObject: ["code": result.code.rawValue, "text": result.text], options: [.withoutEscapingSlashes])
        try writeLine(String(decoding: data, as: UTF8.self), to: .standardOutput)
    } else if !result.text.isEmpty {
        if result.code == .ok, let page = result.text.range(of: CommandReply.pageWarning) {
            let note = result.text[..<page.lowerBound].trimmingCharacters(in: .newlines)
            if !note.isEmpty { try writeLine(terminalText(note)) }
            try writeLine(terminalText(String(result.text[page.lowerBound...])), to: .standardOutput)
        } else {
            try writeLine(terminalText(result.text), to: skill && result.code == .ok ? .standardOutput : .standardError)
        }
    }
} catch { exit(CommandExit.failed.rawValue) }
exit(result.code.rawValue)
