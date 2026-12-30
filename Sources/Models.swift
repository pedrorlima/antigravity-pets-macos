import Foundation

// MARK: - Conversation Models

enum ChatStatus: String, Equatable {
    case running
    case waiting
    case done
    case idle

    var sortOrder: Int {
        switch self {
        case .running: return 0
        case .waiting: return 1
        case .done: return 2
        case .idle: return 3
        }
    }
}

enum ChatSource: String, Equatable {
    case antigravity
    case antigravityIDE

    var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .antigravityIDE: return "Antigravity IDE"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .antigravity: return "com.google.antigravity"
        case .antigravityIDE: return "com.google.antigravity-ide"
        }
    }
}

struct ChatConversation: Identifiable, Equatable {
    let id: String
    let title: String
    let preview: String
    let status: ChatStatus
    let source: ChatSource
    let lastModified: Date
    let lastUserInput: Date
    let projectId: String
    let isSideQuestion: Bool
    let parentId: String?
    let sideQuestions: [ChatConversation]

    init(
        id: String,
        title: String,
        preview: String,
        status: ChatStatus,
        source: ChatSource,
        lastModified: Date,
        lastUserInput: Date,
        projectId: String,
        isSideQuestion: Bool = false,
        parentId: String? = nil,
        sideQuestions: [ChatConversation] = []
    ) {
        self.id = id
        self.title = title
        self.preview = preview
        self.status = status
        self.source = source
        self.lastModified = lastModified
        self.lastUserInput = lastUserInput
        self.projectId = projectId
        self.isSideQuestion = isSideQuestion
        self.parentId = parentId
        self.sideQuestions = sideQuestions
    }

    var sourceLabel: String {
        isSideQuestion ? "Antigravity IDE - Side Question" : source.displayName
    }

    var effectiveLastModified: Date {
        sideQuestions.reduce(lastModified) { max($0, $1.lastModified) }
    }

    var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPreview.isEmpty {
            let firstLine = trimmedPreview.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? trimmedPreview
            return firstLine.count > 48 ? String(firstLine.prefix(48)) + "…" : firstLine
        }
        return "Untitled Chat"
    }

    var relativeTimeString: String {
        let seconds = max(0, Int(Date().timeIntervalSince(lastModified)))
        if seconds < 10 { return "now" }
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        return "\(days)d"
    }
}

// MARK: - Codex Pets Sprite Models

/// Manifest matching the Codex Pets `pet.json` contract.
struct PetManifest: Codable, Equatable {
    let id: String?
    let displayName: String?
    let description: String?
    let spritesheetPath: String?
    let columns: Int?
    let rows: Int?
}

enum SpriteSheetVersion: String, Equatable {
    case v1 // 8x9 (1536x1872, 192x208 cells)
    case v2 // 8x11 (1536x2288, 192x208 cells)
    case custom
}

struct SpriteSheetSpec: Equatable {
    let columns: Int
    let rows: Int
    let version: SpriteSheetVersion
    let cellWidth: Int
    let cellHeight: Int

    /// Infers V1 (8x9), V2 (8x11), or custom grid dimensions from pixel dimensions.
    static func infer(width: Int, height: Int, manifest: PetManifest? = nil) -> SpriteSheetSpec {
        if let cols = manifest?.columns, let rows = manifest?.rows, cols > 0, rows > 0 {
            let version: SpriteSheetVersion = (cols == 8 && rows == 11) ? .v2 : ((cols == 8 && rows == 9) ? .v1 : .custom)
            return SpriteSheetSpec(
                columns: cols,
                rows: rows,
                version: version,
                cellWidth: max(1, width / cols),
                cellHeight: max(1, height / rows)
            )
        }

        // Standard Codex Pets exact dimensions
        if width == 1536 && height == 2288 {
            return SpriteSheetSpec(columns: 8, rows: 11, version: .v2, cellWidth: 192, cellHeight: 208)
        }
        if width == 1536 && height == 1872 {
            return SpriteSheetSpec(columns: 8, rows: 9, version: .v1, cellWidth: 192, cellHeight: 208)
        }

        // Aspect ratio fallback for resized V1/V2 sheets (cell ratio is 192:208 ≈ 0.923)
        if width > 0 && height > 0 {
            let cellAspect = Double(width) / 8.0 / (Double(height) / 11.0)
            let v2Diff = abs(cellAspect - (192.0 / 208.0))
            let v1Aspect = Double(width) / 8.0 / (Double(height) / 9.0)
            let v1Diff = abs(v1Aspect - (192.0 / 208.0))

            if v2Diff < 0.08 && v2Diff <= v1Diff {
                return SpriteSheetSpec(columns: 8, rows: 11, version: .v2, cellWidth: max(1, width / 8), cellHeight: max(1, height / 11))
            }
            if v1Diff < 0.08 {
                return SpriteSheetSpec(columns: 8, rows: 9, version: .v1, cellWidth: max(1, width / 8), cellHeight: max(1, height / 9))
            }
        }

        // Default to standard 8x9 V1 grid
        return SpriteSheetSpec(columns: 8, rows: 9, version: .v1, cellWidth: max(1, width / 8), cellHeight: max(1, height / 9))
    }
}

/// Core animation rows from the Codex Pets sprite contract.
enum PetAnimationState: Int, CaseIterable {
    case idle = 0
    case runningRight = 1
    case runningLeft = 2
    case waving = 3
    case jumping = 4
    case failed = 5
    case waiting = 6

    var frameInterval: TimeInterval {
        switch self {
        case .idle: return 0.22
        case .runningRight, .runningLeft: return 0.12
        case .waving: return 0.14
        case .jumping: return 0.11
        case .failed: return 0.20
        case .waiting: return 0.26
        }
    }
}

// MARK: - Persisted Settings

enum PetScale: String, CaseIterable {
    case small
    case medium
    case large

    var displayName: String {
        switch self {
        case .small: return "Small (96px)"
        case .medium: return "Medium (128px)"
        case .large: return "Large (168px)"
        }
    }

    var pointSize: CGFloat {
        switch self {
        case .small: return 96
        case .medium: return 128
        case .large: return 168
        }
    }
}

final class PetSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let spritePath = "spritePath"
        static let scale = "petScale"
        static let autoHide = "autoHideWhenAntigravityClosed"
        static let windowX = "windowOriginX"
        static let windowY = "windowOriginY"
    }

    @Published var spritePath: String? {
        didSet { defaults.set(spritePath, forKey: Keys.spritePath) }
    }

    @Published var scale: PetScale {
        didSet { defaults.set(scale.rawValue, forKey: Keys.scale) }
    }

    @Published var autoHideWhenAntigravityClosed: Bool {
        didSet { defaults.set(autoHideWhenAntigravityClosed, forKey: Keys.autoHide) }
    }

    init() {
        self.spritePath = defaults.string(forKey: Keys.spritePath)
        if let raw = defaults.string(forKey: Keys.scale), let parsed = PetScale(rawValue: raw) {
            self.scale = parsed
        } else {
            self.scale = .medium
        }
        if defaults.object(forKey: Keys.autoHide) != nil {
            self.autoHideWhenAntigravityClosed = defaults.bool(forKey: Keys.autoHide)
        } else {
            self.autoHideWhenAntigravityClosed = true
        }
    }

    var savedOrigin: CGPoint? {
        guard defaults.object(forKey: Keys.windowX) != nil,
              defaults.object(forKey: Keys.windowY) != nil else {
            return nil
        }
        return CGPoint(x: defaults.double(forKey: Keys.windowX), y: defaults.double(forKey: Keys.windowY))
    }

    func saveOrigin(_ point: CGPoint) {
        defaults.set(Double(point.x), forKey: Keys.windowX)
        defaults.set(Double(point.y), forKey: Keys.windowY)
    }
}
