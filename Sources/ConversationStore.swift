import Foundation
import SQLite3

/// Reads Antigravity conversation summaries directly from SQLite in read-only mode.
final class ConversationStore: ObservableObject {
    @Published private(set) var runningConversations: [ChatConversation] = []
    @Published private(set) var recentConversations: [ChatConversation] = []
    @Published private(set) var finishedCount: Int = 0
    @Published private(set) var lastFinishedEvent: (id: String, title: String, at: Date)?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastError: String?

    private let dbSources: [(path: String, source: ChatSource)]
    private let maxRecentCount: Int
    private var previousRunningIds = Set<String>()
    private var finishedUntilById: [String: Date] = [:]
    private var lastSeenUserInputById: [String: Date] = [:]
    private var recordedSourcesById: [String: ChatSource] = [:]
    private var hasCompletedInitialLoad = false
    private let finishedBadgeDuration: TimeInterval = 30
    private let sourcesDefaultsKey = "conversationSourceById"

    /// Updated by AppController whenever Antigravity or Antigravity IDE becomes frontmost.
    var frontmostAntigravitySource: ChatSource?

    init(dbSources: [(path: String, source: ChatSource)]? = nil, maxRecentCount: Int = 20) {
        self.maxRecentCount = maxRecentCount
        if let dbSources {
            self.dbSources = dbSources
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            self.dbSources = [
                ("\(home)/.gemini/antigravity/conversation_summaries.db", .antigravity),
                ("\(home)/.gemini/antigravity-ide/conversation_summaries.db", .antigravityIDE),
            ]
        }

        if let saved = UserDefaults.standard.dictionary(forKey: sourcesDefaultsKey) as? [String: String] {
            var decoded: [String: ChatSource] = [:]
            for (id, raw) in saved {
                if let source = ChatSource(rawValue: raw) {
                    decoded[id] = source
                }
            }
            self.recordedSourcesById = decoded
        }
    }

    var allConversations: [ChatConversation] {
        runningConversations + recentConversations
    }

    var runningCount: Int {
        let parentRunning = runningConversations.count
        let sideRunning = allSideQuestions.filter { $0.status == .running }.count
        return parentRunning + sideRunning
    }

    var waitingCount: Int {
        let parentWaiting = recentConversations.filter { $0.status == .waiting }.count
        let sideWaiting = allSideQuestions.filter { $0.status == .waiting }.count
        return parentWaiting + sideWaiting
    }

    var doneCount: Int {
        let parentDone = recentConversations.filter { $0.status == .done }.count
        let sideDone = allSideQuestions.filter { $0.status == .done }.count
        return parentDone + sideDone
    }

    private var allSideQuestions: [ChatConversation] {
        (runningConversations + recentConversations).flatMap(\.sideQuestions)
    }

    func markViewed(_ conversationId: String) {
        finishedUntilById.removeValue(forKey: conversationId)
        refresh()
    }

    func refresh() {
        var collected: [ChatConversation] = []
        var foundAnyDB = false
        var succeededAnyDB = false

        for entry in dbSources {
            guard FileManager.default.fileExists(atPath: entry.path) else { continue }
            foundAnyDB = true
            switch Self.loadConversations(from: entry.path, source: entry.source) {
            case .success(let items):
                succeededAnyDB = true
                collected.append(contentsOf: items)
            case .failure(let err):
                DispatchQueue.main.async {
                    self.lastError = err.localizedDescription
                }
            }
        }

        // Preserve the last good list on transient SQLite errors (e.g. SQLITE_BUSY during WAL checkpoint)
        if foundAnyDB && !succeededAnyDB {
            return
        }

        // Load side-question chats from `conversation_parents` (not listed in `conversation_summaries`)
        let now = Date()
        var sideQuestionsRaw: [ChatConversation] = []
        for entry in dbSources {
            guard FileManager.default.fileExists(atPath: entry.path) else { continue }
            sideQuestionsRaw.append(contentsOf: Self.loadSideQuestions(from: entry.path, now: now))
        }

        // Track which app (Antigravity vs Antigravity IDE) was frontmost when the USER sent a message.
        // Using lastUserInput (instead of lastModified) prevents background replies in one app from
        // being misattributed to whichever app happens to be focused right now.
        if hasCompletedInitialLoad, let frontmost = frontmostAntigravitySource {
            var didUpdateSources = false
            for chat in collected {
                let prevUserInput = lastSeenUserInputById[chat.id]
                let userJustSentMessage = (prevUserInput == nil) || (chat.lastUserInput > prevUserInput!)
                if userJustSentMessage {
                    if recordedSourcesById[chat.id] != frontmost {
                        recordedSourcesById[chat.id] = frontmost
                        didUpdateSources = true
                    }
                }
            }
            if didUpdateSources {
                // Keep only the most recent 200 entries so UserDefaults stays tiny
                let validIds = Set(collected.prefix(200).map(\.id))
                recordedSourcesById = recordedSourcesById.filter { validIds.contains($0.key) }
                let rawDict = recordedSourcesById.mapValues(\.rawValue)
                UserDefaults.standard.set(rawDict, forKey: sourcesDefaultsKey)
            }
        }
        for chat in collected {
            lastSeenUserInputById[chat.id] = chat.lastUserInput
        }

        // Detect chats (including side questions) that just transitioned from .running -> not running
        let allForTransitions = collected + sideQuestionsRaw
        let currentRunningIds = Set(allForTransitions.filter { $0.status == .running }.map(\.id))
        var newestFinished: (id: String, title: String, at: Date)?

        if hasCompletedInitialLoad {
            let justFinishedIds = Self.detectFinishedTransitions(
                previousRunning: previousRunningIds,
                currentRunning: currentRunningIds
            )
            for id in justFinishedIds {
                finishedUntilById[id] = now.addingTimeInterval(finishedBadgeDuration)
                if newestFinished == nil, let match = allForTransitions.first(where: { $0.id == id }) {
                    newestFinished = (id: match.id, title: match.displayTitle, at: now)
                }
            }
        } else {
            hasCompletedInitialLoad = true
        }
        previousRunningIds = currentRunningIds

        // Prune expired or re-running finished badges
        finishedUntilById = finishedUntilById.filter { id, expiry in
            expiry > now && !currentRunningIds.contains(id)
        }
        let activeFinishedIds = Set(finishedUntilById.keys)

        // Resolve side-question final statuses and group by parentId
        let resolvedSideQuestions: [ChatConversation] = sideQuestionsRaw.map { sq in
            if sq.status == .running || sq.status == .waiting { return sq }
            if activeFinishedIds.contains(sq.id) {
                return ChatConversation(
                    id: sq.id,
                    title: sq.title,
                    preview: sq.preview,
                    status: .done,
                    source: sq.source,
                    lastModified: sq.lastModified,
                    lastUserInput: sq.lastUserInput,
                    projectId: sq.projectId,
                    isSideQuestion: true,
                    parentId: sq.parentId
                )
            }
            return sq
        }
        var sideQuestionsByParent: [String: [ChatConversation]] = [:]
        for sq in resolvedSideQuestions {
            guard let parentId = sq.parentId, !parentId.isEmpty else { continue }
            sideQuestionsByParent[parentId, default: []].append(sq)
        }
        for key in sideQuestionsByParent.keys {
            sideQuestionsByParent[key]?.sort { lhs, rhs in
                if lhs.status.sortOrder != rhs.status.sortOrder {
                    return lhs.status.sortOrder < rhs.status.sortOrder
                }
                return lhs.lastModified > rhs.lastModified
            }
        }

        // Only show chats updated within the last 24 hours (or with active side questions)
        let cutoff = now.addingTimeInterval(-24 * 3600)
        let recentOnly = collected.filter { chat in
            chat.status == .running
                || chat.lastModified >= cutoff
                || !(sideQuestionsByParent[chat.id]?.isEmpty ?? true)
        }

        // Mark a chat as .waiting when:
        // - its latest transcript turn genuinely awaits user input (ask_question, or recent ?/bash-auth prompt), OR
        // - it just finished running within the last 30 seconds (so the sprite & green dot notify you).
        let resolved: [ChatConversation] = recentOnly.enumerated().map { index, chat in
            let resolvedSource = recordedSourcesById[chat.id] ?? chat.source
            let children = sideQuestionsByParent[chat.id] ?? []
            if chat.status == .running {
                if resolvedSource == chat.source && children.isEmpty { return chat }
                return ChatConversation(
                    id: chat.id,
                    title: chat.title,
                    preview: chat.preview,
                    status: .running,
                    source: resolvedSource,
                    lastModified: chat.lastModified,
                    lastUserInput: chat.lastUserInput,
                    projectId: chat.projectId,
                    sideQuestions: children
                )
            }
            let isJustFinished = activeFinishedIds.contains(chat.id)
            let isPendingQuestion = index < 15 && Self.hasPendingQuestion(
                conversationId: chat.id,
                source: resolvedSource,
                allowTextHeuristic: false
            )
            let finalStatus: ChatStatus
            if isPendingQuestion {
                finalStatus = .waiting
            } else if isJustFinished {
                finalStatus = .done
            } else {
                finalStatus = chat.status
            }
            if finalStatus == chat.status && resolvedSource == chat.source && children.isEmpty {
                return chat
            }
            return ChatConversation(
                id: chat.id,
                title: chat.title,
                preview: chat.preview,
                status: finalStatus,
                source: resolvedSource,
                lastModified: chat.lastModified,
                lastUserInput: chat.lastUserInput,
                projectId: chat.projectId,
                sideQuestions: children
            )
        }

        let sorted = resolved.sorted { lhs, rhs in
            if lhs.status.sortOrder != rhs.status.sortOrder {
                return lhs.status.sortOrder < rhs.status.sortOrder
            }
            return lhs.effectiveLastModified > rhs.effectiveLastModified
        }

        let running = sorted.filter { $0.status == .running }
        let rest = Array(sorted.filter { $0.status != .running }.prefix(maxRecentCount))

        DispatchQueue.main.async {
            self.runningConversations = running
            self.recentConversations = rest
            self.finishedCount = activeFinishedIds.count
            if let newestFinished {
                self.lastFinishedEvent = newestFinished
            }
            self.lastUpdated = Date()
            if foundAnyDB {
                self.lastError = nil
            } else {
                self.lastError = "No Antigravity database found"
            }
        }
    }

    static func detectFinishedTransitions(previousRunning: Set<String>, currentRunning: Set<String>) -> Set<String> {
        previousRunning.subtracting(currentRunning)
    }

    // MARK: - Side Questions (`conversation_parents`)

    /// Loads Antigravity IDE side-question chats recorded in `conversation_parents` (not in `conversation_summaries`).
    static func loadSideQuestions(from dbPath: String, now: Date = Date()) -> [ChatConversation] {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let sql = """
        SELECT cp.conversation_id, cp.parent_id
        FROM conversation_parents cp
        LEFT JOIN conversation_summaries cs ON cs.conversation_id = cp.conversation_id
        WHERE cs.conversation_id IS NULL
          AND cp.parent_id != '' AND cp.parent_id IS NOT NULL;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cutoff = now.addingTimeInterval(-3600)
        var results: [ChatConversation] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0)
            let parentId = columnText(stmt, 1)
            guard !id.isEmpty, !parentId.isEmpty else { continue }

            let transcriptPath = "\(home)/.gemini/antigravity/brain/\(id)/.system_generated/logs/transcript.jsonl"
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: transcriptPath),
                  let modified = attrs[.modificationDate] as? Date,
                  modified >= cutoff,
                  let content = try? String(contentsOfFile: transcriptPath, encoding: .utf8) else {
                continue
            }

            let parsed = parseSideQuestionTranscript(content, fileModified: modified, now: now)
            results.append(ChatConversation(
                id: id,
                title: parsed.title,
                preview: parsed.title,
                status: parsed.status,
                source: .antigravityIDE,
                lastModified: modified,
                lastUserInput: modified,
                projectId: "",
                isSideQuestion: true,
                parentId: parentId
            ))
        }

        return results
    }

    static func parseSideQuestionTranscript(_ content: String, fileModified: Date, now: Date = Date()) -> (title: String, status: ChatStatus) {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        var title = "Side Question"
        var lastType: String?
        var lastStatus: String?
        var lastHasToolCalls = false
        var lastHasAskQuestion = false
        var lastHasContent = false

        for rawLine in lines {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else {
                continue
            }

            if title == "Side Question", type == "USER_INPUT", let text = obj["content"] as? String {
                let cleaned = cleanSideQuestionTitle(text)
                if !cleaned.isEmpty {
                    title = cleaned
                }
            }

            lastType = type
            lastStatus = (obj["status"] as? String)?.uppercased()
            let toolCalls = obj["tool_calls"] as? [[String: Any]] ?? []
            lastHasToolCalls = !toolCalls.isEmpty
            lastHasAskQuestion = toolCalls.contains { ($0["name"] as? String ?? "").lowercased() == "ask_question" }
            let body = (obj["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            lastHasContent = !body.isEmpty
        }

        let isStale = now.timeIntervalSince(fileModified) > 300
        let status: ChatStatus
        if lastHasAskQuestion {
            status = .waiting
        } else if lastType == "PLANNER_RESPONSE", lastStatus == "DONE", !lastHasToolCalls, lastHasContent {
            status = .idle
        } else if !isStale && (lastType == "USER_INPUT" || lastType == "GENERIC" || lastHasToolCalls) {
            status = .running
        } else {
            status = .idle
        }

        return (title, status)
    }

    private static func cleanSideQuestionTitle(_ raw: String) -> String {
        var text = raw
        if let start = text.range(of: "<USER_REQUEST>"), let end = text.range(of: "</USER_REQUEST>") {
            if start.upperBound <= end.lowerBound {
                text = String(text[start.upperBound..<end.lowerBound])
            }
        }
        // Drop any remaining metadata XML-style tags
        while let open = text.range(of: "<"), let close = text[open.lowerBound...].range(of: ">") {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        // Collapse @[path] mentions to just the filename for readability
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map { token -> String in
                let s = String(token)
                if s.hasPrefix("@["), s.hasSuffix("]") {
                    let inner = String(s.dropFirst(2).dropLast())
                    return URL(fileURLWithPath: inner).lastPathComponent
                }
                return s
            }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if collapsed.count > 44 {
            return String(collapsed.prefix(44)) + "…"
        }
        return collapsed
    }

    static func hasPendingQuestion(conversationId: String, source: ChatSource, allowTextHeuristic: Bool = true) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let preferredDir = (source == .antigravityIDE) ? "antigravity-ide" : "antigravity"
        let candidates = preferredDir == "antigravity"
            ? ["antigravity"]
            : ["antigravity-ide", "antigravity"]

        var transcriptPath: String?
        for dirName in candidates {
            let path = "\(home)/.gemini/\(dirName)/brain/\(conversationId)/.system_generated/logs/transcript.jsonl"
            if FileManager.default.fileExists(atPath: path) {
                transcriptPath = path
                break
            }
        }
        guard let transcriptPath,
              let handle = FileHandle(forReadingAtPath: transcriptPath) else { return false }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        let readBytes = min(fileSize, 32_768)
        guard readBytes > 0 else { return false }
        try? handle.seek(toOffset: fileSize - readBytes)
        guard let data = try? handle.read(upToCount: Int(readBytes)),
              let tail = String(data: data, encoding: .utf8) else {
            return false
        }
        return detectPendingQuestion(inTranscriptTail: tail, allowTextHeuristic: allowTextHeuristic)
    }

    /// Parses the tail of a `transcript.jsonl` file and returns true if the latest turn
    /// is waiting for user input (e.g., an unanswered `ask_question`, a question, or a bash/auth request).
    static func detectPendingQuestion(inTranscriptTail tail: String, allowTextHeuristic: Bool = true) -> Bool {
        let lines = tail.split(separator: "\n", omittingEmptySubsequences: true)
        for rawLine in lines.reversed() {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else {
                continue
            }

            if type == "USER_INPUT" {
                return false
            }

            if type == "PLANNER_RESPONSE" {
                if let toolCalls = obj["tool_calls"] as? [[String: Any]] {
                    for call in toolCalls {
                        let name = (call["name"] as? String ?? "").lowercased()
                        if name == "ask_question" {
                            return true
                        }
                    }
                }

                if let content = obj["content"] as? String {
                    let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    return allowTextHeuristic && textRequestsUserAction(trimmed)
                }
                return false
            }
        }
        return false
    }

    private static func textRequestsUserAction(_ text: String) -> Bool {
        let lower = text.lowercased()
        let lastParagraph = lower
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last(where: { !$0.isEmpty }) ?? lower

        if lastParagraph.hasSuffix("?") {
            return true
        }

        let actionPhrases = [
            "please run",
            "run this command",
            "run the following",
            "sign in",
            "log in",
            "authenticate",
            "approve",
            "confirm before",
            "which option",
            "would you like me to",
            "let me know which",
            "please provide",
            "enter your",
            "complete the payment",
        ]
        return actionPhrases.contains { lastParagraph.contains($0) }
    }

    /// Maps raw Antigravity SQLite columns into a ChatStatus.
    /// `.waiting` is detected via `hasPendingQuestion(conversationId:source:)` when a chat is idle.
    static func classifyStatus(rawStatus: String, notFullyIdle: Bool, lastModified: Date, lastUserInput: Date) -> ChatStatus {
        let upper = rawStatus.uppercased()
        if upper.contains("RUNNING") || notFullyIdle {
            return .running
        }
        return .idle
    }

    static func loadConversations(from dbPath: String, source: ChatSource) -> Result<[ChatConversation], Error> {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openResult = sqlite3_open_v2(dbPath, &db, flags, nil)
        guard openResult == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(openResult))"
            if let db { sqlite3_close(db) }
            return .failure(NSError(domain: "ConversationStore", code: Int(openResult), userInfo: [NSLocalizedDescriptionKey: message]))
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 2000)

        let sql = """
        SELECT
            conversation_id,
            title,
            preview,
            status,
            not_fully_idle,
            last_modified_time,
            last_user_input_time,
            project_id
        FROM conversation_summaries
        WHERE killed = 0
          AND (parent_conversation_id = '' OR parent_conversation_id IS NULL)
          AND (TRIM(title) != '' OR TRIM(preview) != '')
        ORDER BY last_modified_time DESC
        LIMIT 50;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let message = String(cString: sqlite3_errmsg(db))
            return .failure(NSError(domain: "ConversationStore", code: -1, userInfo: [NSLocalizedDescriptionKey: message]))
        }
        defer { sqlite3_finalize(stmt) }

        var results: [ChatConversation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0)
            let title = columnText(stmt, 1)
            let preview = columnText(stmt, 2)
            let rawStatus = columnText(stmt, 3)
            let notFullyIdle = sqlite3_column_int(stmt, 4) != 0
            let modifiedStr = columnText(stmt, 5)
            let userInputStr = columnText(stmt, 6)
            let projectId = columnText(stmt, 7)

            let lastModified = parseSQLiteDate(modifiedStr) ?? Date.distantPast
            let lastUserInput = parseSQLiteDate(userInputStr) ?? lastModified
            let status = classifyStatus(
                rawStatus: rawStatus,
                notFullyIdle: notFullyIdle,
                lastModified: lastModified,
                lastUserInput: lastUserInput
            )

            results.append(ChatConversation(
                id: id,
                title: title,
                preview: preview,
                status: status,
                source: source,
                lastModified: lastModified,
                lastUserInput: lastUserInput,
                projectId: projectId
            ))
        }

        return .success(results)
    }

    private static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    static func parseSQLiteDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize space separator to T for ISO8601 parsing (Go/SQLite format: "2026-12-19 23:46:03.190128+00:00")
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")

        let fracFormatter = ISO8601DateFormatter()
        fracFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fracFormatter.date(from: normalized) { return d }

        let basicFormatter = ISO8601DateFormatter()
        basicFormatter.formatOptions = [.withInternetDateTime]
        if let d = basicFormatter.date(from: normalized) { return d }

        // Fallback when fractional seconds have > 3 digits and older parser balks
        if let dotIdx = normalized.firstIndex(of: "."),
           let tzIdx = normalized[dotIdx...].firstIndex(where: { $0 == "+" || $0 == "Z" || $0 == "-" }) {
            let truncated = String(normalized[..<dotIdx]) + String(normalized[tzIdx...])
            if let d = basicFormatter.date(from: truncated) { return d }
        }

        return nil
    }
}
