import Foundation
import CoreGraphics
import SQLite3

@main
enum ActivityTests {
    typealias Detector = ProcessAndSessionDetector
    typealias Entry = Detector.ProcessEntry

    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("board-" + UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions/2027/01/01")
        let ag = home.appendingPathComponent(".gemini/antigravity")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: ag, withIntermediateDirectories: true)
        let now = Date()
        let iso = ISO8601DateFormatter()
        let cwd = "/tmp/demo"
        let detector = Detector(homeDir: home.path)
        func proc(_ id: Int32, _ name: String, _ args: String, _ parent: Int32 = 1) -> Entry {
            Entry(pid: id, ppid: parent, cpu: 12, elapsedSeconds: 500,
                  executablePath: "/bin/" + name, executableName: name, args: "/bin/" + name + " " + args)
        }
        let server = proc(990001, "codex", "app-server --listen stdio")
        let sandbox = proc(990002, "codex", "sandbox macos -c a=b -- /bin/node --working-dir /tmp/demo")
        let sandbox2 = proc(990003, "codex", "-c foo=bar sandbox macos -- /bin/node")
        let worker = proc(990004, "cursor-agent", "worker --worker-dir /tmp/demo --worker-api-socket /tmp/s")
        let ls = proc(990005, "language_server", "--override_ide_name antigravity")
        let noise = [server, sandbox, sandbox2, worker, ls, proc(990006, "node", "/bin/cursor-agent --worker-dir=/tmp/demo"),
                     proc(990007, "node", "/opt/node_modules/@openai/codex/bin/codex.js sandbox macos"),
                     proc(990008, "node", "server.mjs /bin/codex exec"), proc(990009, "agy", "--help"),
                     proc(990010, "claude", ""), proc(990011, "codex", "mcp list"),
                     proc(990012, "codex", ""), proc(990013, "agy", ""), proc(990014, "codex", "login status")]
        var failed = 0
        var checks = 0
        func check(_ name: String, _ n: Int, _ processes: [Entry], _ later: TimeInterval = 0,
                   _ test: (MonitorSnapshot) -> Bool = { _ in true }) {
            let result = detector.detect(processes: processes, now: now.addingTimeInterval(later))
            checks += 1
            if result.totalRunningCount != n || result.items.count != n || result.totalFinishedCount != 0 ||
                !result.items.allSatisfy({ $0.state == .running }) || !test(result) {
                print("FAIL", name, "expected", n, "got", result.totalRunningCount, "finished", result.totalFinishedCount)
                failed += 1
            }
        }
        func log(_ id: String, _ events: [String], source: Any = "vscode", when: TimeInterval = 0, padding: Int = 0) throws {
            let stamp = iso.string(from: now.addingTimeInterval(when))
            var data = Data()
            func add(_ type: String, _ payload: [String: Any]) throws {
                data.append(try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": stamp, "payload": payload]))
                data.append(10)
            }
            try add("session_meta", ["cwd":cwd, "source":source, "originator":"Codex Desktop", "base_instructions":String(repeating:"a",count:21000)])
            try add("turn_context", ["cwd":cwd, "model":"test", "sandbox_policy":["type":"read-only"]])
            if padding > 0 { try add("response_item", ["text":String(repeating:"a",count:padding)]) }
            for event in events { try add("event_msg", ["type":event]) }
            try data.write(to: sessions.appendingPathComponent(id + ".jsonl"), options:.atomic)
        }
        check("idle workers and helpers", 0, noise)
        check("stream workers are idle", 0, [proc(990024,"agy","--input-format stream-json"), proc(990025,"claude","--print --input-format stream-json")])
        check("one-shot prompt can mention status", 1, [proc(990026,"claude","--print status")])
        check("one-shot Cursor", 1, [proc(990015,"cursor-agent","--print hello")])
        check("Codex exec wrapper", 1, [proc(990016,"node","/bin/codex exec -C /tmp/demo hello"),proc(990017,"codex","exec -C /tmp/demo hello",990016)])
        check("worker gone", 0, [])
        check("unattributed exec helper", 0, [proc(990018,"codex","exec")])
        check("worker with print flag", 0, [proc(990019,"cursor-agent","--print --worker-dir=/tmp/demo")])
        try log("one", ["task_started"])
        check("one task with two sandboxes and worker", 1, [server,sandbox,sandbox2,worker])
        try log("two", ["task_started"])
        check("independent same-directory sessions", 2, [server])
        try log("two", ["task_started","task_complete"])
        try log("helper", ["task_started"], source:["subagent":["thread_spawn":["depth":1]]], padding: 70000)
        try log("guardian", ["task_started"], source:["subagent":["other":"guardian"]], padding: 70000)
        check("no helper, guardian or finished rows", 1, [server])
        try log("one", ["task_started","turn_aborted"])
        check("aborted", 0, [server])
        try log("one", ["task_started","request_user_input"])
        check("needs input", 0, [server])
        try log("one", ["task_started","item_completed"], when:-600)
        check("old events in touched file", 0, [server])
        try log("one", ["task_started"], source:"exec")
        check("dead exec despite desktop daemon", 0, [server])
        let exec = proc(990020,"codex","exec -C /tmp/demo -s read-only hello")
        check("exec and session only once", 1, [server,exec]) { $0.items.first?.id == "codex-session|one" }
        try log("one", ["task_started","task_complete"], source:"exec")
        check("exec winding down", 0, [server,exec])
        try log("one", ["task_started","exec_approval_request","approval_response","exec_command_begin"])
        check("approved and resumed", 1, [server])
        try log("one", ["task_started"], source:"cli")
        check("old terminal with no CLI", 0, [server])
        check("live terminal turn", 1, [server,proc(990021,"codex","-C /tmp/demo")])
        try log("one", ["task_started"], when:-20)
        let newServer = Entry(pid: 990028, ppid: 1, cpu: 0, elapsedSeconds: 1, executablePath: "/bin/codex",
                              executableName: "codex", args: "/bin/codex app-server")
        check("new daemon cannot adopt stale task", 0, [newServer])
        try log("one", ["task_started"])
        check("desktop closed", 0, [])
        check("silent session expires", 0, [server], 200)
        try log("one", ["task_started","task_complete","item_completed"])
        check("late bookkeeping", 0, [server])
        try log("one", ["task_started","item_completed"], padding:100000)
        check("cold start restores long metadata", 1, [server]) { $0.items.first?.projectName == "demo" && $0.items.first?.modelName == "test" }
        let file = sessions.appendingPathComponent("one.jsonl")
        let stream = try FileHandle(forWritingTo: file)
        try stream.seekToEnd()
        func append(_ line: String) throws {
            try stream.write(contentsOf: Data(line.utf8))
        }
        let current = iso.string(from: now)
        try append("{\"timestamp\":\"\(current)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_comp")
        check("split update",1,[server])
        try append("lete\"}}\n")
        check("complete on second half",0,[server])
        try append("{\"timestamp\":\"\(current)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n")
        try append("{\"timestamp\":\"\(current)\",\"type\":\"turn_context\",\"payload\":{\"model\":\"newModel\"}}\n")
        try append("{\"type\":\"response_item\",\"payload\":\"" + String(repeating:"z", count:340000) + "\"}\n")
        check("large delta keeps new start",1,[server]) { $0.items.first?.modelName == "newModel" }
        try stream.close()
        let restarted = Detector(homeDir: home.path).detect(processes:[server], now:now)
        if restarted.items.first?.modelName != "newModel" || restarted.totalRunningCount != 1 { failed += 1; print("FAIL cold restart") }
        checks += 1
        try log("one", ["task_complete"])
        // Quota may arrive before context and after completion. It cannot wake a turn.
        let resetHour = Int(now.timeIntervalSince1970) + 3600
        let resetWeek = resetHour + 86400
        let hour = ["window_minutes": 300, "used_percent": 85, "resets_at": resetHour]
        let week = ["window_minutes": 10080, "used_percent": 38, "resets_at": resetWeek]
        func usage(_ limits: [String: Any]?, _ secondsAgo: Double = 0, context: Bool = false) throws {
            var payload: [String: Any] = ["type": "token_count", "rate_limits": limits ?? NSNull() as Any]
            if context {
                payload["info"] = ["last_token_usage": ["total_tokens": 200], "model_context_window": 1000] as [String: Any]
            }
            let event: [String: Any] = ["type":"event_msg", "timestamp":iso.string(from:now.addingTimeInterval(-secondsAgo)), "payload":payload]
            let out = try FileHandle(forWritingTo: file)
            defer { try? out.close() }
            try out.seekToEnd()
            try out.write(contentsOf: JSONSerialization.data(withJSONObject:event) + Data([10]))
        }
        try usage(["limit_id":"codex", "primary":week, "secondary":NSNull()], 12)
        check("week alone before any context", 0, [server]) {
            $0.quota?.weekly?.remainingPercent == 62 && $0.quota?.hourly == nil && $0.indicator == .idle
        }
        try log("one", ["task_started"])
        try usage(["primary":hour,"secondary":week], 11, context:true)
        check("two windows and independent context", 1, [server]) {
            $0.items.first?.tokenUsage?.remainingPercent == 80 &&
            $0.quota?.hourly?.remainingPercent == 15 && $0.quota?.weekly?.remainingPercent == 62 &&
            $0.quota?.hourly?.resetsAt?.timeIntervalSince1970 == Double(resetHour) &&
            $0.quota?.weekly?.resetsAt?.timeIntervalSince1970 == Double(resetWeek)
        }
        try usage(["primary":week, "secondary":hour, "plan_type":"pro"], 10)
        check("reverse order after context", 1, [server]) {
            $0.quota?.hourly?.minutes == 300 && $0.quota?.weekly?.minutes == 10080 &&
            $0.quota?.plan == "pro" && $0.items.first?.tokenUsage?.remainingPercent == 80
        }
        try usage(nil, 9)
        try usage(["primary":week], 30)
        try usage(["limit_id":"other","primary":week], 8)
        check("older, null and unrelated records do not replace limits", 1, [server]) { $0.quota?.plan == "pro" }
        try log("one", ["task_complete"])
        try usage(["primary":week,"secondary":["window_minutes":60,"used_percent":100,"resets_at":resetHour]], 7)
        check("zero remaining is a value and reset expires only that window", 0, [server]) {
            guard let q = $0.quota, let h = q.hourly, let w = q.weekly, let reset = h.resetsAt else { return false }
            return h.remainingPercent == 0 && !h.isExpired(at:reset.addingTimeInterval(-1), sampledAt:q.sampledAt) &&
                h.isExpired(at:reset, sampledAt:q.sampledAt) && !w.isExpired(at:reset, sampledAt:q.sampledAt)
        }
        try usage(["primary": ["window_minutes":300, "used_percent":0]], 6)
        check("hour alone does not inherit weekly or reset", 0, [server]) {
            $0.quota?.hourly?.remainingPercent == 100 && $0.quota?.hourly?.resetsAt == nil && $0.quota?.weekly == nil
        }
        try usage(["primary":["window_minutes":1440,"used_percent":100],"secondary":["window_minutes":10080,"used_percent":false,"resets_at":resetWeek]], 5)
        check("day is not hour, invalid percent does not hide a valid reset", 0, [server]) {
            $0.quota?.hourly == nil && $0.quota?.weekly?.remainingPercent == nil && $0.quota?.weekly?.resetsAt != nil
        }
        try usage(["primary":week], 4)
        check("quota-only refresh while idle", 0, [server]) { $0.quota?.weekly?.remainingPercent == 62 }
        check("week persists while idle", 0, [server], 660) { $0.quota?.weekly?.remainingPercent == 62 }
        let idle = Detector(homeDir:home.path).detect(processes:[server], now:now.addingTimeInterval(660))
        checks += 1
        if idle.quota?.weekly?.remainingPercent != 62 || idle.indicator != .idle {
            failed += 1
            print("FAIL restore limits after idle restart")
        }

        var conn: OpaquePointer?
        precondition(sqlite3_open(ag.appendingPathComponent("conversation_summaries.db").path, &conn) == SQLITE_OK)
        defer { sqlite3_close(conn) }
        func sql(_ text: String) { precondition(sqlite3_exec(conn, text, nil, nil, nil) == SQLITE_OK) }
        sql("CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT, status TEXT, last_modified_time TEXT, last_user_input_time TEXT, parent_conversation_id TEXT, killed INTEGER, source TEXT, not_fully_idle INTEGER)")
        func row(_ id: String, _ status: String, _ age: TimeInterval = 0, _ parent: String = "", _ killed: Int = 0) {
            let stamp = iso.string(from: now.addingTimeInterval(-age))
            sql("INSERT INTO conversation_summaries VALUES ('\(id)','demo','[]','CASCADE_RUN_STATUS_\(status)','\(stamp)','\(stamp)','\(parent)',\(killed),'',1)")
        }
        row("idle","IDLE"); row("old","RUNNING",1000); row("child","RUNNING",0,"other")
        row("killed","RUNNING",0,"",1); row("cancel","CANCELLING")
        check("busy shared server, no active user task",0,[ls])
        row("real","RUNNING",30)
        for i in 0..<15 { row("idle\(i)","IDLE") }
        check("active not eclipsed by idle records",1,[ls]) { $0.items.first?.id == "ag-conv|real" }
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE'")
        check("finished disappears immediately",0,[ls])
        let own = UUID().uuidString
        row(own,"RUNNING",500)
        let folder = ag.appendingPathComponent("conversations")
        try fm.createDirectory(at:folder, withIntermediateDirectories:true)
        try Data().write(to:folder.appendingPathComponent(UUID().uuidString + ".db-wal"))
        check("unrelated WAL cannot wake stale summary",0,[ls])
        try Data().write(to:folder.appendingPathComponent(own + ".db-wal"))
        check("live per-session WAL",1,[ls])
        check("stale per-session WAL",0,[ls],300)
        sql("UPDATE conversation_summaries SET source='CORTEX_TRAJECTORY_SOURCE_CLI' WHERE conversation_id='\(own)'")
        check("ignore CLI mirror in desktop",0,[ls])
        let cliDir = ag.deletingLastPathComponent().appendingPathComponent("antigravity-cli")
        try fm.createDirectory(at:cliDir, withIntermediateDirectories:true)
        sql("UPDATE conversation_summaries SET last_modified_time='\(current)' WHERE conversation_id='\(own)'")
        try fm.copyItem(at:ag.appendingPathComponent("conversation_summaries.db"), to:cliDir.appendingPathComponent("conversation_summaries.db"))
        let quotaCLI = proc(990101, "agy", "usage --json")
        let usageHelper = proc(990102, "agy", "--print helper", 990101)
        let ownMarker = proc(990103, "sh", "wrapper", ProcessInfo.processInfo.processIdentifier)
        let ownChild = proc(990104, "agy", "--print helper", 990103)
        check("usage does not wake mirrored CLI", 0, [ls, quotaCLI])
        check("usage child precedes parent in ps", 0, [usageHelper, quotaCLI])
        check("board descendants never start tasks", 0, [ownChild, ownMarker])
        check("usage does not hide a live stream", 1, [ls, quotaCLI, proc(990105, "agy", "--input-format stream-json")])
        check("usage in a real prompt", 1, [proc(990106, "agy", "--print usage")])

        func quotaJSON(_ groups: [[String: Any]], status: String = "SUCCESS", command: String = "usage") throws -> AntigravityQuota? {
            let root: [String: Any] = ["status":status,"command":["name":command,"data":["groups":groups]] as [String:Any]]
            let json = try JSONSerialization.data(withJSONObject:root)
            return AntigravityQuota(json: String(decoding:json,as:UTF8.self), at:now)
        }
        let shortReset = iso.string(from: now.addingTimeInterval(120))
        let longReset = iso.string(from: now.addingTimeInterval(604800))
        let gemini: [String:Any] = ["name":"Gemini Models","buckets":[
            ["window":"5h","remaining_fraction":0.1,"reset_time":shortReset],
            ["window":"weekly","remaining_fraction":0.691,"reset_time":longReset]]]
        let thirdParty: [String:Any] = ["name":"Claude and GPT models","buckets":[
            ["window":"weekly","remaining_fraction":0.888,"reset_time":longReset],
            ["window":"5h","remaining_fraction":0.67,"reset_time":"invalid"]]]
        let pools = try quotaJSON([thirdParty,gemini])
        check("separate AG groups and direct remaining fractions",0,[]) { _ in
            guard let groups = pools?.groups, groups.count == 2 else { return false }
            return groups[0].model == "Gemini" && groups[0].weekly?.remainingPercent == 69 &&
                groups[0].hourly?.remainingPercent == 10 && groups[1].model == "Claude/GPT" &&
                groups[1].weekly?.remainingPercent == 89 && groups[1].hourly?.remainingPercent == 67 &&
                groups[1].hourly?.resetsAt == nil
        }
        check("AG independent resets and early refresh",0,[]) { _ in
            guard let group = pools?.groups.first, let h = group.hourly, let w = group.weekly,
                  let reset = h.resetsAt else { return false }
            return reset == iso.date(from:shortReset) && w.resetsAt == iso.date(from:longReset) &&
                h.isExpired(at:reset,sampledAt:now) && !w.isExpired(at:reset,sampledAt:now) &&
                pools?.nextRefresh == reset.addingTimeInterval(2)
        }
        let partial = try quotaJSON([["name":"Gemini Models","buckets":[
            ["window":"weekly","remaining_fraction":0],["window":"daily","remaining_fraction":1]]]])
        check("AG zero, missing 5h, no other models",0,[]) { _ in
            partial?.groups.count == 1 && partial?.groups.first?.weekly?.remainingPercent == 0 &&
                partial?.groups.first?.hourly == nil && partial?.nextRefresh == now.addingTimeInterval(300)
        }
        let failedStatus = try quotaJSON([gemini],status:"ERROR")
        let wrongCommand = try quotaJSON([gemini],command:"models")
        let malformed = try quotaJSON([["name":"Gemini Models","buckets":[
            ["window":"5h","remaining_fraction":1.2],["window":"weekly","remaining_fraction":true]]]])
        check("invalid quota data is never a balance",0,[]) { _ in
            failedStatus == nil && wrongCommand == nil && malformed == nil &&
                AntigravityQuota(json:"{",at:now) == nil
        }
        check("active stream and mirrored row",1,[ls,proc(990027,"agy","--input-format stream-json")])
        check("CLI gone while mirror remains",0,[ls])
        // V2 must keep its token details without treating usage as a new turn.
        func event(_ id: String, _ text: String) throws {
            let handle = try FileHandle(forWritingTo: sessions.appendingPathComponent(id + ".jsonl"))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("{\"timestamp\":\"\(current)\",\"type\":\"event_msg\",\"payload\":\(text)}\n".utf8))
        }
        let counts = #"{"type":"token_count","info":{"last_token_usage":{"total_tokens":40,"input_tokens":33,"cached_input_tokens":11,"output_tokens":7},"total_token_usage":{"total_tokens":210},"model_context_window":100}}"#
        let newer = #"{"type":"token_count","info":{"last_token_usage":{"total_tokens":52},"model_context_window":100}}"#
        try log("one", [])
        try event("one", counts)
        check("usage is not work",0,[server])
        try event("one", #"{"type":"task_started"}"#)
        check("turn keeps usage received first",1,[server]) { snapshot in
            guard let item = snapshot.items.first, let u = item.tokenUsage else { return false }
            return item.modelName == "test" && item.accessMode == .readOnly && u.remainingPercent == 60 &&
                u.contextUsedTokens == 40 && u.contextWindowTokens == 100 && u.lastInputTokens == 33 &&
                u.lastCachedTokens == 11 && u.lastOutputTokens == 7 && u.sessionTotalTokens == 210
        }
        try event("two",newer)
        check("no cross-session pollution",1,[server]) { $0.items.first?.tokenUsage?.remainingPercent == 60 }
        try event("one", #"{"type":"mcp_tool_call_begin"}"#)
        try event("one",newer)
        check("active tool usage refresh",1,[server]) {
            $0.items.first?.tokenUsage?.remainingPercent == 48
        }
        try event("one", #"{"type":"task_complete"}"#)
        try event("one",counts)
        check("late usage after finish",0,[server])
        try log("one",["task_started","turn_aborted"])
        try event("one",counts)
        check("late usage after abort",0,[server])
        try log("one",["task_started","waiting_for_input"])
        try event("one",counts)
        check("late usage while waiting",0,[server])
        try log("one",["task_started"],when:-180)
        try event("one",counts)
        check("usage cannot renew stale turn",0,[server])
        try log("one",["task_started"],source:"exec")
        try event("one",counts)
        check("exec and desktop keep only CLI usage",1,[server,exec]) { $0.items.first?.tokenUsage?.contextUsedTokens == 40 }

        // Antigravity summaries may lag the transcript. A terminal response wins over a stale RUNNING flag.
        let logDir = ag.appendingPathComponent("brain/real/.system_generated/logs")
        try fm.createDirectory(at:logDir, withIntermediateDirectories:true)
        let transcript = logDir.appendingPathComponent("transcript.jsonl")
        let planner = #"{"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{}],"model":"gemini-4-carbon","input_tokens":10,"cache_read_tokens":4,"output_tokens":2}"#
        let finished = #"{"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[]}"#
        let shell = proc(990031,"zsh","-c run --id real",ls.pid)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING' WHERE conversation_id='real'")
        try Data("last_selected_agent_model: \"gemini-4-example\"\n".utf8).write(to:ag.appendingPathComponent("antigravity_state.pbtxt"))
        check("model fallback with missing transcript",1,[ls]) { $0.items.first?.modelName == "gemini-4-example" }
        try Data((planner + "\n").utf8).write(to:transcript)
        check("planner with tools shows model and ring",1,[ls]) { snap in
            guard let task = snap.items.first, let u = task.tokenUsage else { return false }
            return task.modelName == "gemini-4-carbon" && task.metadataTag == "Carbon" &&
                u.contextUsedTokens == 16 && u.contextWindowTokens == 1_048_576 &&
                u.lastInputTokens == 14 && u.lastCachedTokens == 4 && u.lastOutputTokens == 2
        }
        try Data((planner + "\n" + finished + "\n").utf8).write(to:transcript)
        check("final planner response wins even with live child",0,[ls,shell])
        try Data((finished + "\n{\"type\":\"TOKEN_USAGE\"}\n").utf8).write(to:transcript)
        check("usage after final planner response",0,[ls,shell])
        try Data((planner + "\n").utf8).write(to:transcript)
        try fm.setAttributes([.modificationDate:now.addingTimeInterval(-150)],ofItemAtPath:transcript.path)
        check("stale log outranks fresh database",0,[ls])
        try fm.setAttributes([.modificationDate:now.addingTimeInterval(-42)],ofItemAtPath:transcript.path)
        check("45 second V2 active log",1,[ls])
        try fm.setAttributes([.modificationDate:now.addingTimeInterval(-46)],ofItemAtPath:transcript.path)
        check("45 second V2 transcript cutoff",0,[ls])
        check("activity belongs to exact conversation",1,[ls,shell]) { $0.items.first?.id == "ag-conv|real" }
        check("helper cannot renew activity",0,[ls,proc(990032,"codex","sandbox macos --id real",ls.pid),
              proc(990033,"node","mcp-entry.mjs real",ls.pid),proc(990034,"cursor-agent","worker --worker-dir real",ls.pid)])
        check("tool id is not a substring",0,[ls,proc(990035,"zsh","-c run --id really",ls.pid)])
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING', workspace_uris='[\"file:///tmp/shared\"]' WHERE conversation_id='real' OR conversation_id='old'")
        let shared = proc(990036,"zsh","-c run /tmp/shared",ls.pid)
        check("ambiguous workspace does not wake multiple tasks",0,[ls,shared])
        check("id resolves ambiguity",1,[ls,proc(990037,"zsh","-c run /tmp/shared --id real",ls.pid)]) { $0.items.first?.id == "ag-conv|real" }
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id='old'")
        check("directory alone is not a task",0,[ls,shared])
        try fm.removeItem(at:transcript)
        try fm.createSymbolicLink(at:transcript,withDestinationURL:ag.appendingPathComponent("antigravity_state.pbtxt"))
        check("unsafe transcript never falls back to summary",0,[ls,shell])
        try fm.removeItem(at:transcript)
        try Data((planner + "\n").utf8).write(to:transcript)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id='real'")
        check("idle before transcript catches up",0,[ls,shell])

        // CLI metadata must come from its own transcript, without a desktop mirror.
        let cliLogDir = cliDir.appendingPathComponent("brain/" + own + "/.system_generated/logs")
        try fm.createDirectory(at:cliLogDir, withIntermediateDirectories:true)
        let cliTranscript = cliLogDir.appendingPathComponent("transcript.jsonl")
        let cliPlanner = planner.replacingOccurrences(of:"gemini-4-carbon", with:"gemini-4-neon")
        try Data((String(repeating:"z", count:55000) + "\n" + cliPlanner + "\n").utf8).write(to:cliTranscript)
        let agy = proc(990038,"agy","--input-format stream-json")
        check("CLI model and usage from bounded tail",1,[ls,agy]) {
            $0.runningBrands == [.antigravity] && $0.items.first?.modelName == "gemini-4-neon" && $0.items.first?.tokenUsage?.contextUsedTokens == 16
        }
        try Data((finished + "\n").utf8).write(to:cliTranscript)
        check("finished CLI stream does not count",0,[ls,agy])
        // A real executable plus provider-specific activity, never a title or old directory.
        func installed(_ title: String, _ name: String, _ id: Int32) throws -> Entry {
            let binary = home.appendingPathComponent("Applications/\(title).app/Contents/MacOS/" + name)
            try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories:true)
            try Data().write(to: binary)
            try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath: binary.path)
            return Entry(pid:id,ppid:1,cpu:80,elapsedSeconds:999,executablePath:binary.path,executableName:name,args:binary.path)
        }
        func record(_ path: String, _ object: [String:Any]) throws {
            let target = home.appendingPathComponent(path)
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try (JSONSerialization.data(withJSONObject:object) + Data([10])).write(to:target,options:.atomic)
        }
        let claudeCLI = proc(995001, "claude", "-p hello")
        let wbCLI = proc(995002, "codebuddy", "--print hello")
        let ghCLI = proc(995090,"copilot","-p use")
        let remoteSet = #"{"tasks":[{"id":"a","state":"in_progress"},{"id":"a","state":"in_progress"},{"id":"b","state":"idle"},{"id":"c","state":"queued"},{"id":"d","state":"waiting_for_user"},{"id":"e","state":"completed"},{"id":"f","state":"in_progress","archived_at":"2027-01-01"}]}"#
        check("Copilot only in progress and unarchived",0,[]) { _ in
            CopilotCloud.parse(remoteSet)?.count == 1 && CopilotCloud.parse("{}") == nil
        }
        detector.copilotCloud = { enabled, _ in enabled ? CopilotCloud(count: 2) : nil }
        detector.cloudEnabled = { $0 == "GitHub Copilot" }
        check("no Copilot app, no cloud task",0,[]) { $0.cloud.isEmpty }
        check("Copilot cloud roster excludes local mirror",2,[ghCLI]) {
            $0.runningBrands == [.tool("GitHub Copilot")]
        }
        detector.cloudEnabled = { _ in false }
        check("no cached remote lights after stop",1,[ghCLI])
        let grokCLI = proc(995003, "grok", "--prompt=hello")
        let geminiCLI = proc(995004, "node", "/opt/node_modules/@google/gemini-cli/bundle/gemini.js -p hello")
        let copilotCLI = proc(995005, "copilot", "-p hello")
        check("independent tool names", 5, [claudeCLI,wbCLI,grokCLI,geminiCLI,copilotCLI]) {
            Set($0.items.map(\.executorName)) == ["Claude Code","WorkBuddy","Grok","Gemini CLI","GitHub Copilot"]
        }
        check("cross-brand child remains separate",2,[claudeCLI,proc(995006,"opencode","run hello",995001)])
        check("node wrapper and provider collapse",1,[proc(995007,"node","/opt/node_modules/@anthropic-ai/claude-code/cli.js -p hello"),proc(995008,"claude","-p hello",995007)])
        check("not a CLI task",0,[proc(995009,"claude","--print --input-format stream-json"),
            proc(995010,"workbuddy","worker -p x"),proc(995011,"grok","usage -p foo"),
            proc(995012,"node","/tmp/bin/claude-helper -p hello"),proc(995013,"Chrome","Claude WorkBuddy Grok -p run"),
            proc(995014,"claude","--print"),proc(995015,"codebuddy","--type=renderer -p x")])
        let buildApp = try installed("Grok Build","Cursor",995016)
        let buildHost = proc(995017,"grok-agents","daemon")
        let botApp = try installed("Grok Bot","Grok Bot",995018)
        let botPath = home.appendingPathComponent("Applications/Grok Bot.app/Contents/Frameworks/Grok Bot Helper.app/Contents/MacOS/Grok Bot Helper").path
        let botWorker = Entry(pid:995019,ppid:botApp.pid,cpu:91,elapsedSeconds:300,
                              executablePath:botPath,executableName:"Grok Bot Helper",args:"--type=utility")
        let allHosts = [buildApp,buildHost,botApp,botWorker]
        let heartbeat = ".grok/agent-host-daemon/lifecycle/heartbeat.json"
        let botFile = ".grokbot/local-exec-daemon.json"
        let ms = now.timeIntervalSince1970 * 1000
        func setTurns(_ n:Int, _ pid:Int32 = 995017, stopped:Bool = false) throws {
            try record(heartbeat,["activeTurns":n,"pid":pid,"wallMs":ms,"stopping":stopped])
        }
        try setTurns(0)
        try record(botFile,["inflightCount":0,"pid":botWorker.pid,"servingAt":ms])
        check("installed alone not recognized",0,[]) { $0.recognized.isEmpty && $0.quota == nil }
        check("live Grok daemons only",0,allHosts) { $0.recognized == ["Grok Bot","Grok Build"] && $0.hasGrok && $0.unmetered.isEmpty }
        try setTurns(2)
        check("Build alone has only its own light",2,allHosts) {
            $0.runningBrands == [.tool("Grok Build")]
        }
        try record(botFile,["inflightCount":3,"pid":botWorker.pid,"servingAt":ms])
        check("two Build turns and one Bot session",3,allHosts) {
            $0.items.filter { $0.executorName == "Grok Build" }.count == 2 && $0.runningBrands == [.tool("Grok Bot"),.tool("Grok Build")]
        }
        check("stale status files",0,allHosts,35)
        check("no worker",0,[buildApp,botApp])
        try setTurns(1,995123)
        check("mismatched heartbeat PID",0,[buildApp,buildHost])
        try record(heartbeat,["activeTurns":true,"pid":buildHost.pid,"wallMs":ms,"stopping":false])
        check("invalid boolean heartbeat",0,[buildApp,buildHost])
        try setTurns(1,stopped:true)
        check("Grok stopping",0,[buildApp,buildHost])
        try setTurns(0)
        try record(botFile,["inflightCount":0,"pid":botWorker.pid,"servingAt":ms])
        check("stop immediately",0,allHosts) { $0.runningBrands.isEmpty }
        // The real sidebar reported work while the local executor stayed at zero.
        let botProcesses = [botApp,botWorker]
        detector.monitorReport = { date in
            MonitorReport(monitorPID: 1, sampledAt: date, entries: [
                .init(name: "Grok Bot", pid: botApp.pid, sample: .init(state: .working(1)))
            ])
        }
        check("independent Bot monitor with zero local tools",1,botProcesses) {
            $0.runningBrands == [.tool("Grok Bot")] && $0.menuRows([]).first?.running == true
        }
        detector.monitorReport = { _ in nil }
        check("monitor lost clears active Bot without claiming idle",0,botProcesses) {
            $0.grokBotState == .monitorOffline && $0.uncertain && $0.runningBrands.isEmpty
        }
        detector.monitorReport = nil
        detector.grokBotReader = { _ in .working(1) }
        check("Grok Bot cloud only with zero local tools",1,botProcesses) {
            $0.runningBrands == [.tool("Grok Bot")] && $0.items.first?.projectName == "云端任务" &&
                $0.menuRows([]).first?.running == true
        }
        try record(botFile,["inflightCount":3,"pid":botWorker.pid,"servingAt":ms])
        check("cloud and local tools count once",1,botProcesses)
        detector.grokBotReader = { _ in .idle }
        check("local worker alone still counts once",1,botProcesses)
        try record(botFile,["inflightCount":0,"pid":botWorker.pid,"servingAt":ms])
        check("cloud stopped and no local tools",0,botProcesses) { $0.runningBrands.isEmpty }
        detector.grokBotReader = { _ in .needsAccess }
        check("access denied is not activity",0,botProcesses) { $0.grokBotState == .needsAccess }
        detector.grokBotReader = { _ in .working(2) }
        check("cloud without local daemon",2,[botApp]) { $0.runningBrands == [.tool("Grok Bot")] }
        check("no ghost after host quit",0,[]) { $0.grokBotState == .closed }
        detector.grokBotReader = { _ in .unavailable }
        check("unreadable sidebar clears stale lights",0,botProcesses) { $0.grokBotState == .unavailable }
        check("only exact running button statuses",0,[]) { _ in
            GrokBotState.isWorking("Grok Bot, 主 Bot, 工作中") &&
                GrokBotState.isWorking("Bot 2, Working") &&
                !GrokBotState.isWorking("Grok Bot, 主 Bot") &&
                !GrokBotState.isWorking("工作中, 主 Bot, 待批准") &&
                !GrokBotState.isWorking("工作中") &&
                !GrokBotState.isWorking("Grok Bot 正在工作") &&
                !GrokBotState.isWorking("Grok Bot, 未工作中")
        }
        let buildCloud = #"{"bcId":"abc","status":"RUNNING","source":"GLASS","isArchived":false,"isKilled":false}"#
        let botCloud = #"{"bcId":"xyz","status":"RUNNING","source":"GROK_BOT","isArchived":false,"isKilled":false}"#
        let cloudRows = [buildCloud, buildCloud, botCloud].joined(separator:"\n")
        check("Grok status query itself and helpers excluded",0,[
            proc(995088,"grok","cloud list --status running"),
            proc(995089,"grok","--prompt helper",995088)])
        check("cloud list rejects partial or malformed output",0,[]) { _ in
            GrokCloud.parse(buildCloud+"\n{") == nil && GrokCloud.parse("error") == nil &&
            GrokCloud.parse("") == GrokCloud() && GrokCloud.parse(cloudRows) == GrokCloud(build:1,bot:1)
        }
        check("no guessing provider or counting completed/killed/archived/subagents",0,[]) { _ in
            ["FINISHED","CREATING","ERROR","ARCHIVED","WAITING_FOR_USER"].allSatisfy {
                GrokCloud.parse(buildCloud.replacingOccurrences(of:"RUNNING",with:$0)) == GrokCloud()
            } && ["SAND_CODING_SUBAGENT","AS_SUBAGENT_FROM_CLOUD","AUTOMATIONS","UNKNOWN"].allSatisfy {
                GrokCloud.parse(buildCloud.replacingOccurrences(of:"GLASS",with:$0)) == GrokCloud()
            } && GrokCloud.parse(buildCloud.replacingOccurrences(of:"false",with:"true")) == GrokCloud()
        }
        detector.grokCloud = { _,_ in GrokCloud.parse(cloudRows) }
        check("Grok remote without either desktop host",2,[]) {
            $0.runningBrands == [.tool("Grok Build"),.tool("Grok Bot")]
        }
        detector.grokBotReader = { _ in .working(1) }
        check("Grok remote and Bot list overlap once",2,allHosts)
        detector.grokCloud = { _,_ in GrokCloud() }
        check("fresh idle query clears cloud-only activity",0,[])
        detector.grokCloud = { _,_ in GrokCloud.parse(cloudRows) }
        detector.grokBotReader = { _ in .unavailable }
        try fm.removeItem(atPath:buildApp.executablePath)
        check("uninstall only Build keeps the other subscription",1,[botApp]) {
            $0.recognized == ["Grok Bot"] && $0.hasGrok
        }
        try fm.removeItem(atPath:botApp.executablePath)
        check("uninstall with leftover heartbeat",0,allHosts) { $0.recognized.isEmpty }
        detector.grokCloud = { _,_ in nil }
        let wbLog = ".codebuddy/projects/demo/work.jsonl"
        let claudeLog = ".claude/projects/demo/session.jsonl"
        try record(wbLog,["timestamp":current,"type":"message","role":"user","cwd":cwd])
        try record(claudeLog,["timestamp":current,"type":"user","cwd":cwd])
        check("history without host",0,[]) { $0.recognized.isEmpty }
        check("Claude interactive turn by session",1,[proc(995025,"claude","--resume session")])
        check("Claude idle or different session",0,[proc(995026,"claude","--resume other")])
        check("WorkBuddy CLI active directory",1,[proc(995027,"codebuddy","--cwd /tmp/demo")])
        check("WorkBuddy idle helper",0,[proc(995028,"codebuddy","--cwd /tmp/demo --input-format stream-json")])
        let claudeApp = try installed("Claude","Claude",995021)
        let buddyApp = try installed("WorkBuddy","WorkBuddy",995022)
        check("desktop live turns",2,[buddyApp,claudeApp]) {
            Set($0.items.map(\.executorName)) == ["WorkBuddy","Claude"]
        }
        check("desktop and CLI mirror",1,[buddyApp,wbCLI])
        check("desktop stalled",0,[buddyApp,claudeApp],61)
        try record(wbLog,["timestamp":current,"type":"message","role":"assistant","status":"incomplete"])
        try record(claudeLog,["timestamp":current,"type":"assistant","message":["stop_reason":"end_turn"]])
        check("completed and interrupted desktop turns",0,[buddyApp,claudeApp])
        var reads = 0
        var sample = CloudSample(state: .working(1))
        detector.cloudReader = { name, pid in
            if name == "WorkBuddy" && pid == buddyApp.pid { reads += 1; return sample }
            return CloudSample(state: .unavailable)
        }
        check("opt-in needed before reading a new app",0,[buddyApp]) { _ in reads == 0 }
        detector.cloudEnabled = { $0 == "WorkBuddy" }
        check("WorkBuddy online task without local work",1,[buddyApp]) {
            reads == 1 && $0.runningBrands == [.tool("WorkBuddy")] && $0.cloud.first?.state == .working(1)
        }
        check("no read after quit",0,[]) { reads == 1 && $0.cloud.isEmpty && $0.runningBrands.isEmpty }
        check("cloud and CLI not counted twice",1,[buddyApp,wbCLI])
        sample = CloudSample(state: .working(2))
        check("dedup leaves a second cloud task",2,[buddyApp,wbCLI])
        sample = CloudSample(state: .idle)
        check("cloud stopped immediately",0,[buddyApp]) { $0.runningBrands.isEmpty }
        try record(wbLog,["timestamp":current,"type":"message","role":"user","cwd":cwd])
        check("terminal list overrides earlier WorkBuddy user event",0,[buddyApp])
        try record(wbLog,["timestamp":current,"type":"message","role":"assistant","status":"completed"])
        sample = CloudSample(state: .unavailable)
        check("no light on unavailable status",0,[buddyApp]) { $0.cloud.first?.state == .unavailable }
        let weekly = ProviderWindow(label: "周", window: QuotaWindow(minutes: 10080, remainingPercent: 0, resetsAt: now.addingTimeInterval(30)), sampledAt: now)
        let short = ProviderWindow(label: "5 小时", window: QuotaWindow(minutes: 300, remainingPercent: 93, resetsAt: now.addingTimeInterval(15)), sampledAt: now)
        sample = CloudSample(state:.idle, quotas:[short,weekly])
        check("two windows one weekly label and no false activity",0,[buddyApp]) {
            let rows = $0.weeklySummary(at:now,antigravity:nil,agyUnavailable:false,grok:nil,grokUnavailable:false)
            return $0.usage["WorkBuddy"]?.count == 2 && rows.count == 1 && rows.first?.values.map(\.label) == ["0%"]
        }
        sample = CloudSample(state:.unavailable)
        check("retained meter expires at reset",0,[buddyApp],17) { $0.usage["WorkBuddy"] == [weekly] }
        check("reset removes meter, not installation",0,[buddyApp],32) { $0.usage.isEmpty && $0.recognized.contains("WorkBuddy") }
        sample = CloudSample(state:.idle,quotas:[short])
        check("no hourly balance in weekly strip",0,[buddyApp]) {
            $0.weeklySummary(at:now,antigravity:nil,agyUnavailable:false,grok:nil,grokUnavailable:false).isEmpty
        }
        sample = CloudSample(state:.needsAccess)
        check("revoked access invalidates cached balance",0,[buddyApp]) { $0.usage.isEmpty }
        try fm.removeItem(atPath:buddyApp.executablePath)
        try fm.removeItem(atPath:claudeApp.executablePath)
        check("unused leftovers do not pin providers",0,[buddyApp,claudeApp]) { $0.recognized.isEmpty && $0.cloud.isEmpty && $0.usage.isEmpty }
        let electron = try installed("WorkBuddy AI","Electron",995031)
        detector.cloudReader = { app, _ in CloudSample(state: app == "WorkBuddy" ? .working(1) : .idle) }
        check("WorkBuddy AI desktop",1,[electron]) { $0.recognized == ["WorkBuddy"] }
        try fm.removeItem(atPath:electron.executablePath)
        detector.cloudEnabled = { _ in false }
        func grokReport(_ percent: String, _ period: String = "weekly", _ status: String = "ok", reset: String? = nil) -> GrokQuota? {
            let raw = #"{"status":"\#(status)","period":"\#(period)","usedPercent":\#(percent),"resetsAt":"\#(reset ?? longReset)","payAsYouGo":{"mode":"enabled","usedPercent":99}}"#
            return GrokQuota(json: raw, at: now)
        }
        check("Grok single shared plan, not pay-as-you-go",0,[]) { _ in
            let plan = grokReport("12.25")
            return plan?.weekly.remainingPercent == 88 && plan?.weekly.resetsAt == iso.date(from:longReset) &&
                plan?.nextRefresh == now.addingTimeInterval(300)
        }
        check("Grok exact depletion and full allowance",0,[]) { _ in
            grokReport("100")?.weekly.remainingPercent == 0 && grokReport("0")?.weekly.remainingPercent == 100
        }
        check("Grok unsupported window or invalid response",0,[]) { _ in
            grokReport("20","monthly") == nil && grokReport("20","weekly","error") == nil &&
            grokReport("true") == nil && grokReport("-1") == nil && grokReport("101") == nil &&
            grokReport("null") == nil && grokReport("0",reset:"invalid") == nil && grokReport("0",reset:current) == nil
        }
        check("Grok reset schedules early refresh",0,[]) { _ in
            grokReport("1",reset:shortReset)?.nextRefresh == iso.date(from:shortReset)?.addingTimeInterval(2)
        }
        check("Grok usage and child never count as work",0,[proc(995080,"grok","usage --json"),
            proc(995081,"grok","-p helper",995080)])
        var weeklySnapshot = MonitorSnapshot(items: [], totalRunningCount: 0, totalFinishedCount: 0,
            lastActiveAt: nil, sampledAt: now, quota: CodexQuota(["primary": hour, "secondary": week], at: now),
            recognized: ["Grok Bot", "Grok Build", "WorkBuddy"], antigravityAvailable: true)
        func summary(_ at: Date, _ agy: AntigravityQuota?, _ grok: GrokQuota?, stale: Bool = false) -> [WeeklyQuota] {
            weeklySnapshot.weeklySummary(at: at, antigravity: agy, agyUnavailable: stale, grok: grok, grokUnavailable: stale)
        }
        check("compact weekly only, grouped by app", 0, []) { _ in
            let rows = summary(now, pools, grokReport("1.61"))
            return rows.map(\.brand) == [.codex, .antigravity, .tool("Grok Build"), .tool("Grok Bot")] &&
                rows.map { $0.values.map(\.label) } == [["62%"], ["69%", "89%"], [], ["98.4%"]]
        }
        check("compact missing is different from depleted", 0, []) { _ in
            summary(now, partial, nil).map { $0.values.map(\.label) } == [["62%"], ["0%"], [], ["—"]]
        }
        check("compact reset and refresh failure hide old balances", 0, []) { _ in
            let expired = summary(now.addingTimeInterval(604801), pools, grokReport("1"))
            let offline = summary(now, pools, grokReport("1"), stale: true)
            return expired.flatMap(\.values).allSatisfy { $0.label == "—" } &&
                offline.dropFirst().flatMap(\.values).allSatisfy { $0.label == "—" }
        }
        let desktopRows = summary(now, pools, grokReport("2"))
        check("separate lights share just one balance", 0, []) { _ in
            weeklySnapshot.runningBrands = [.tool("Grok Bot")]
            let a = weeklySnapshot.menuRows(desktopRows)
            weeklySnapshot.runningBrands = [.tool("Grok Build")]
            let b = weeklySnapshot.menuRows(desktopRows)
            weeklySnapshot.runningBrands = [.tool("Grok Build"),.tool("Grok Bot")]
            let both = weeklySnapshot.menuRows(desktopRows)
            weeklySnapshot.runningBrands = []
            return a.filter(\.running).map(\.brand) == [.tool("Grok Bot")] &&
                b.filter(\.running).map(\.brand) == [.tool("Grok Build")] &&
                both.filter(\.running).count == 2 && both.flatMap(\.values).filter { $0.label == "98%" }.count == 1
        }
        for only in ["Grok Bot","Grok Build"] {
            weeklySnapshot.recognized = [only]
            check("one Grok client only",0,[]) { _ in
                let rows = summary(now,pools,grokReport("12"))
                return rows.count == 3 && rows.last?.brand == .tool(only) && rows.last?.values.first?.label == "88%"
            }
        }
        weeklySnapshot.recognized = ["Grok"]
        check("four weekly percentages fit with both Grok clients",0,[]) { _ in
            let area = CGRect(x: 0, y: 1074.5, width: 751, height: 37.5)
            return MenuStripLayout.frame(in: area, width: MenuStripLayout.width(for: desktopRows)) != nil
        }
        let menuBase = summary(now, pools, grokReport("2"))
        check("menu standby and quota polling never light up", 0, noise + [quotaCLI, proc(996010, "grok", "usage --json")]) {
            $0.menuRows(menuBase).allSatisfy { !$0.running }
        }
        let codexActivity = proc(996011, "codex", "exec -C /tmp/demo hello")
        let single = detector.detect(processes: [codexActivity], now: now).menuRows(menuBase)
        check("menu reacts to same-count provider swap", 1, [grokCLI]) {
            let other = $0.menuRows(menuBase)
            return single != other && single.filter(\.running).map(\.brand) == [.codex] &&
                other.filter(\.running).map(\.brand) == [.grok] && single.map(\.values) == other.map(\.values)
        }
        check("menu multiple agents and simultaneous work", 3, [codexActivity, grokCLI, wbCLI]) {
            Set($0.menuRows(menuBase).filter(\.running).map(\.brand)) == [.codex, .grok, .tool("WorkBuddy")]
        }
        check("running without quota has mark but no fake balance", 1, [codexActivity]) {
            let rows = $0.menuRows([])
            return rows.count == 1 && rows.first?.running == true && rows.first?.brand == .codex && rows.first?.values.isEmpty == true
        }
        let many = (0..<8).map { proc(Int32(996100+$0), "codex", "exec -C /tmp/pulse\($0) hello") }
        let capped = detector.detect(processes: many + [grokCLI], now: now)
        checks += 1
        if capped.items.count != 8 || capped.totalRunningCount != 9 ||
            capped.menuRows(menuBase).filter(\.running).map(\.brand) != [.codex, .grok] {
            print("FAIL ninth active task missing from menu", capped.totalRunningCount)
            failed += 1
        }
        check("idle after simultaneous work clears every light", 0, []) {
            $0.menuRows(menuBase) == menuBase && $0.menuRows([]).isEmpty
        }
        weeklySnapshot.antigravityAvailable = false
        weeklySnapshot.recognized = ["Claude"]
        weeklySnapshot.quota = CodexQuota(["primary":hour], at:now)
        check("no phantom brands or hourly fallback", 0, []) { _ in summary(now, pools, grokReport("1")).isEmpty }
        check("menu capsule inside camera safe zone with room for menus", 0, []) { _ in
            let area = CGRect(x: 0, y: 1074.5, width: 751, height: 37.5)
            guard let strip = MenuStripLayout.frame(in: area, width: 226) else { return false }
            return area.contains(strip) && strip.minX >= 490 && strip.maxX < area.maxX &&
                MenuStripLayout.frame(in: CGRect(x: 0, y: 900, width: 550, height: 32), width: 226) == nil &&
                MenuStripLayout.frame(in: nil, width: 226) == nil
        }
        let claudeBinary = try installed("Claude","Claude",995101)
        let rate = #"{"saved_at":\#(Int(now.timeIntervalSince1970)),"seven_day":{"used_percentage":21}}"#
        let target = home.appendingPathComponent(".claude/rate_limits.json")
        try Data(rate.utf8).write(to:target)
        check("installed Claude plus fresh quota but no running process",0,[]) { $0.usage["Claude"]?.first?.window.remainingPercent == 79 }
        try fm.removeItem(atPath:claudeBinary.executablePath)
        check("quota file only cannot advertise uninstalled client",0,[]) { $0.usage.isEmpty && !$0.recognized.contains("Claude") }
        let started = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        let poller = CloudPoller<GrokCloud>(fetch: {
            started.signal()
            _ = release.wait(timeout: .now() + 1)
            return GrokCloud(build:1)
        }, active: { $0.build > 0 })
        check("fresh cloud poll is asynchronous",0,[]) { _ in
            poller.read(enabled:true,now:Date()) == nil && started.wait(timeout:.now()+1) == .success
        }
        _ = poller.read(enabled:false,now:Date())
        release.signal()
        Thread.sleep(forTimeInterval:0.03)
        check("worker reply after uninstall cannot light up",0,[]) { _ in
            poller.read(enabled:true,now:Date()) == nil
        }
        release.signal()
        try MonitorProtocolTests.run()
        try MonitorChannelTests.run()
        BotListTests.run()
        try ScopedAccessTests.run()
        try CloudStatusTests.run()
        try ProviderFeedsTests.run()
        print("Activity checks", checks, "failures", failed)
        if failed != 0 { exit(1) }
    }
}
