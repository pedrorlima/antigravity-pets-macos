import AppKit
import CoreGraphics
import Foundation
import SQLite3

@main
struct TestRunner {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: Bool, _ name: String) {
        if condition {
            passed += 1
            print("PASS: \(name)")
        } else {
            failed += 1
            print("FAIL: \(name)")
        }
    }

    static func main() {
        // 1. SpriteSheetSpec inference
        let v1 = SpriteSheetSpec.infer(width: 1536, height: 1872)
        check(v1.version == .v1 && v1.columns == 8 && v1.rows == 9 && v1.cellWidth == 192 && v1.cellHeight == 208, "V1 exact dimensions (1536x1872)")

        let v2 = SpriteSheetSpec.infer(width: 1536, height: 2288)
        check(v2.version == .v2 && v2.columns == 8 && v2.rows == 11 && v2.cellWidth == 192 && v2.cellHeight == 208, "V2 exact dimensions (1536x2288)")

        let v2Half = SpriteSheetSpec.infer(width: 768, height: 1144)
        check(v2Half.version == .v2 && v2Half.columns == 8 && v2Half.rows == 11, "V2 scaled aspect inference (768x1144)")

        let manifest = PetManifest(id: "custom", displayName: "Custom Pet", description: nil, spritesheetPath: "sheet.png", columns: 4, rows: 2)
        let custom = SpriteSheetSpec.infer(width: 400, height: 200, manifest: manifest)
        check(custom.version == .custom && custom.columns == 4 && custom.rows == 2 && custom.cellWidth == 100 && custom.cellHeight == 100, "Manifest grid override")

        // 2. Date parsing
        let parsedGo = ConversationStore.parseSQLiteDate("2026-12-19 23:46:03.190128+00:00")
        check(parsedGo != nil, "Parses SQLite/Go fractional timestamp with space")

        let parsedIso = ConversationStore.parseSQLiteDate("2026-12-19T23:46:03Z")
        check(parsedIso != nil, "Parses standard ISO8601 timestamp")

        // 3. Status classification
        let now = Date()
        check(ConversationStore.classifyStatus(rawStatus: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: false, lastModified: now, lastUserInput: now) == .running, "RUNNING status maps to .running")
        check(ConversationStore.classifyStatus(rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: true, lastModified: now, lastUserInput: now) == .running, "notFullyIdle maps to .running")
        check(ConversationStore.classifyStatus(rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false, lastModified: now.addingTimeInterval(-300), lastUserInput: now) == .idle, "Recent idle maps to .idle until observed transitioning from running")
        check(ConversationStore.classifyStatus(rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false, lastModified: now.addingTimeInterval(-10800), lastUserInput: now) == .idle, "Old idle maps to .idle")

        // 4. SQLite read-only loading & filtering
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("agypets-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        check(sqlite3_open(tempDB, &db) == SQLITE_OK, "Open temp SQLite DB")

        let setupSQL = """
        CREATE TABLE conversation_summaries (
          conversation_id TEXT PRIMARY KEY,
          title TEXT NOT NULL DEFAULT '',
          preview TEXT NOT NULL DEFAULT '',
          step_count INTEGER NOT NULL DEFAULT 0,
          last_modified_time DATETIME NOT NULL,
          workspace_uris TEXT NOT NULL DEFAULT '',
          status TEXT NOT NULL DEFAULT '',
          source TEXT NOT NULL DEFAULT '',
          project_id TEXT NOT NULL DEFAULT '',
          agent_name TEXT NOT NULL DEFAULT '',
          parent_conversation_id TEXT NOT NULL DEFAULT '',
          nesting_depth INTEGER NOT NULL DEFAULT 0,
          battle_id TEXT NOT NULL DEFAULT '',
          winning_conversation_id TEXT NOT NULL DEFAULT '',
          not_fully_idle NUMERIC NOT NULL DEFAULT 0,
          killed NUMERIC NOT NULL DEFAULT 0,
          last_user_input_time DATETIME NOT NULL,
          last_user_input_step_index INTEGER NOT NULL DEFAULT -1,
          app_data_dir TEXT NOT NULL DEFAULT '',
          raw_summary BLOB,
          group_id TEXT NOT NULL DEFAULT ''
        );
        INSERT INTO conversation_summaries (conversation_id, title, preview, status, not_fully_idle, killed, parent_conversation_id, last_modified_time, last_user_input_time, project_id) VALUES
          ('c1', 'Active Build', '', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '', '2026-12-19 23:46:03.190128+00:00', '2026-12-19 23:45:00+00:00', 'p1'),
          ('c2', 'Killed Chat', '', 'CASCADE_RUN_STATUS_IDLE', 0, 1, '', '2026-12-19 23:40:00+00:00', '2026-12-19 23:40:00+00:00', 'p1'),
          ('c3', 'Child Subagent', '', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, 'c1', '2026-12-19 23:46:00+00:00', '2026-12-19 23:46:00+00:00', 'p1'),
          ('c4', '', '', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '', '2026-12-19 23:40:00+00:00', '2026-12-19 23:40:00+00:00', 'p1'),
          ('c5', '', 'Preview Fallback Title', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '', '2026-12-19 23:30:00+00:00', '2026-12-19 23:30:00+00:00', 'p1');
        """
        check(sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK, "Seed temp SQLite DB")
        sqlite3_close(db)

        switch ConversationStore.loadConversations(from: tempDB, source: .antigravity) {
        case .success(let chats):
            check(chats.count == 2, "Filters killed, child, and empty chats (got \(chats.count))")
            check(chats.first?.id == "c1" && chats.first?.status == .running, "Loads running chat accurately")
            check(chats.contains { $0.id == "c5" && $0.displayTitle == "Preview Fallback Title" }, "Uses preview when title is empty")
        case .failure(let err):
            check(false, "loadConversations failed: \(err.localizedDescription)")
        }

        // 5. Built-in sprite sheet frames
        let builtIn = SpriteEngine.makeBuiltInDefault()
        check(PetAnimationState.allCases.allSatisfy { !builtIn.frames(for: $0).isEmpty }, "Built-in pet has frames for all animation states")

        // 6. pet.json package loading
        let pkgDir = tempDir.appendingPathComponent("sample-pet")
        try! FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        let pkgManifest = """
        {"id":"sample","displayName":"Sample Cat","spritesheetPath":"sheet.png","columns":2,"rows":2}
        """
        try! pkgManifest.write(to: pkgDir.appendingPathComponent("pet.json"), atomically: true, encoding: .utf8)

        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 4, y: 36, width: 24, height: 24)) // top-left cell only (row 0, col 0)
        let cgImg = ctx.makeImage()!
        let pngRep = NSBitmapImageRep(cgImage: cgImg)
        let pngData = pngRep.representation(using: .png, properties: [:])!
        try! pngData.write(to: pkgDir.appendingPathComponent("sheet.png"))

        switch SpriteEngine.load(from: pkgDir.path) {
        case .success(let sheet):
            check(sheet.displayName == "Sample Cat", "Loads displayName from pet.json")
            check(sheet.spec.columns == 2 && sheet.spec.rows == 2, "Uses columns/rows from pet.json")
            check(sheet.frames(for: .idle).count == 1, "Drops blank cells in sprite sheet")
        case .failure(let err):
            check(false, "SpriteEngine.load(pet.json folder) failed: \(err.localizedDescription)")
        }

        // 7. Live read-only smoke test against real Antigravity DB (if present)
        let realDB = FileManager.default.homeDirectoryForCurrentUser.path + "/.gemini/antigravity/conversation_summaries.db"
        if FileManager.default.fileExists(atPath: realDB) {
            switch ConversationStore.loadConversations(from: realDB, source: .antigravity) {
            case .success(let realChats):
                check(!realChats.isEmpty, "Reads live Antigravity conversation DB (\(realChats.count) chats)")
            case .failure(let err):
                check(false, "Live DB read failed: \(err.localizedDescription)")
            }
        }

        // 8. Pending question / bash-auth detection in transcript.jsonl tail
        let askQuestionTail = """
        {"type":"USER_INPUT","content":"help me deploy"}
        {"type":"PLANNER_RESPONSE","tool_calls":[{"name":"ask_question","args":{"questions":[]}}]}
        """
        check(ConversationStore.detectPendingQuestion(inTranscriptTail: askQuestionTail), "Detects unanswered ask_question tool call")

        let authTail = """
        {"type":"USER_INPUT","content":"login"}
        {"type":"PLANNER_RESPONSE","content":"Please run `gcloud auth login` in your terminal to authenticate."}
        """
        check(!ConversationStore.detectPendingQuestion(inTranscriptTail: authTail, allowTextHeuristic: false), "Ignores plain-text question/auth phrasing when strict mode is enabled")
        check(ConversationStore.detectPendingQuestion(inTranscriptTail: authTail, allowTextHeuristic: true), "Detects bash/auth request when text heuristic is enabled")

        let doneTail = """
        {"type":"USER_INPUT","content":"build it"}
        {"type":"PLANNER_RESPONSE","content":"Done! Built and launched AntigravityPets.app cleanly."}
        """
        check(!ConversationStore.detectPendingQuestion(inTranscriptTail: doneTail), "Does not mark completed reply as waiting")

        let answeredTail = """
        {"type":"PLANNER_RESPONSE","tool_calls":[{"name":"ask_question","args":{}}]}
        {"type":"USER_INPUT","content":"option A"}
        """
        check(!ConversationStore.detectPendingQuestion(inTranscriptTail: answeredTail), "Clears waiting once USER_INPUT arrives")

        let finishedSet = ConversationStore.detectFinishedTransitions(previousRunning: ["c1", "c2"], currentRunning: ["c2"])
        check(finishedSet == ["c1"], "Detects chat transitioning from running to finished")
        check(ConversationStore.detectFinishedTransitions(previousRunning: ["c1"], currentRunning: ["c1", "c2"]).isEmpty, "Does not trigger finished when a new chat starts running")

        // 9. Side-question transcript parsing
        let sqRunning = """
        {"type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\\n@[/tmp/UserRepository.java] fix compile error\\n</USER_REQUEST>"}
        {"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"read_file"}]}
        """
        let sqRunningParsed = ConversationStore.parseSideQuestionTranscript(sqRunning, fileModified: now, now: now)
        check(sqRunningParsed.status == .running, "Side question with pending tool call is .running")
        check(sqRunningParsed.title == "UserRepository.java fix compile error", "Extracts clean side-question title (got '\(sqRunningParsed.title)')")

        let sqDone = """
        {"type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\\nwhy did this fail?\\n</USER_REQUEST>"}
        {"type":"PLANNER_RESPONSE","status":"DONE","content":"Line 42 was missing an import."}
        """
        let sqDoneParsed = ConversationStore.parseSideQuestionTranscript(sqDone, fileModified: now, now: now)
        check(sqDoneParsed.status == .idle, "Completed side question is .idle")

        let sqStale = ConversationStore.parseSideQuestionTranscript(sqRunning, fileModified: now.addingTimeInterval(-600), now: now)
        check(sqStale.status == .idle, "Stale incomplete side question falls back to .idle")

        // 10. Parent effectiveLastModified considers side-question children while keeping own lastModified
        let parentTime = now.addingTimeInterval(-1560) // 26m ago
        let childTime = now.addingTimeInterval(-120)   // 2m ago
        let child = ChatConversation(id: "sq1", title: "UserRepository.java", preview: "", status: .idle, source: .antigravityIDE, lastModified: childTime, lastUserInput: childTime, projectId: "", isSideQuestion: true, parentId: "p1")
        let parent = ChatConversation(id: "p1", title: "Implement Phase 4", preview: "", status: .idle, source: .antigravityIDE, lastModified: parentTime, lastUserInput: parentTime, projectId: "", sideQuestions: [child])
        check(parent.lastModified == parentTime, "Parent keeps its own lastModified for display")
        check(parent.effectiveLastModified == childTime, "Parent effectiveLastModified uses latest child for sorting")

        print("\nSummary: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
