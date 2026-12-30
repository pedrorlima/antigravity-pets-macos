import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - ViewModel

final class PetViewModel: ObservableObject {
    @Published var currentFrameImage: NSImage?
    @Published var spriteSheet: LoadedSpriteSheet
    @Published var animationState: PetAnimationState = .idle
    @Published var spriteLoadMessage: String?
    @Published var isHovering = false
    @Published var isDropTargeted = false
    @Published var hoveredConversationID: String?
    var didDrag = false
    var isDragging = false
    var dragStartMouse: CGPoint = .zero

    let store: ConversationStore
    let settings: PetSettings

    private var frameIndex = 0
    private var animationTimer: Timer?
    private var waveUntil: Date?
    private var celebrateUntil: Date?

    init(store: ConversationStore, settings: PetSettings) {
        self.store = store
        self.settings = settings

        if let saved = settings.spritePath, case .success(let loaded) = SpriteEngine.load(from: saved) {
            self.spriteSheet = loaded
        } else {
            self.spriteSheet = SpriteEngine.makeBuiltInDefault()
        }

        self.currentFrameImage = spriteSheet.frames(for: .idle).first
        startAnimationLoop()
    }

    func updateAnimationStateFromChats() {
        let now = Date()
        let desired: PetAnimationState
        if let waveUntil, waveUntil > now {
            desired = .waving
        } else if let celebrateUntil, celebrateUntil > now {
            desired = .jumping
        } else if store.runningCount > 0 {
            desired = .runningRight
        } else if isHovering {
            desired = .waving
        } else if store.waitingCount > 0 || store.finishedCount > 0 {
            desired = .waiting
        } else {
            desired = .idle
        }

        if desired != animationState {
            animationState = desired
            frameIndex = 0
            advanceFrame()
            restartTimerForCurrentState()
        }
    }

    func triggerWave(duration: TimeInterval = 1.4) {
        waveUntil = Date().addingTimeInterval(duration)
        updateAnimationStateFromChats()
    }

    func triggerCelebrate(duration: TimeInterval = 4.5) {
        celebrateUntil = Date().addingTimeInterval(duration)
        updateAnimationStateFromChats()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1) { [weak self] in
            self?.updateAnimationStateFromChats()
        }
    }

    func triggerErrorFlash() {
        animationState = .failed
        frameIndex = 0
        advanceFrame()
        restartTimerForCurrentState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.updateAnimationStateFromChats()
        }
    }

    func loadSprite(from path: String) {
        switch SpriteEngine.load(from: path) {
        case .success(let loaded):
            let managedPath = SpriteEngine.importCopy(from: path)
            spriteSheet = loaded
            settings.spritePath = managedPath
            spriteLoadMessage = "Saved \(loaded.displayName) (\(loaded.spec.columns)×\(loaded.spec.rows))"
            frameIndex = 0
            triggerWave(duration: 1.6)
            clearMessageLater()
        case .failure(let error):
            spriteLoadMessage = error.localizedDescription
            triggerErrorFlash()
            clearMessageLater()
        }
    }

    func resetToBuiltIn() {
        spriteSheet = SpriteEngine.makeBuiltInDefault()
        settings.spritePath = nil
        spriteLoadMessage = "Reset to built-in Astro Buddy"
        frameIndex = 0
        triggerWave(duration: 1.2)
        clearMessageLater()
    }

    private func clearMessageLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.spriteLoadMessage = nil
        }
    }

    private func startAnimationLoop() {
        restartTimerForCurrentState()
    }

    private func restartTimerForCurrentState() {
        animationTimer?.invalidate()
        let interval = animationState.frameInterval
        animationTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.advanceFrame()
        }
        if let timer = animationTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func advanceFrame() {
        let now = Date()
        if let waveUntil, waveUntil <= now {
            self.waveUntil = nil
            updateAnimationStateFromChats()
        }
        if let celebrateUntil, celebrateUntil <= now {
            self.celebrateUntil = nil
            updateAnimationStateFromChats()
        }
        let frames = spriteSheet.frames(for: animationState)
        guard !frames.isEmpty else { return }
        currentFrameImage = frames[frameIndex % frames.count]
        frameIndex = (frameIndex + 1) % frames.count
    }

    deinit {
        animationTimer?.invalidate()
    }
}

// MARK: - Floating Pet View

struct PetSpriteView: View {
    @ObservedObject var viewModel: PetViewModel
    @ObservedObject var store: ConversationStore
    @ObservedObject var settings: PetSettings
    let onToggleMenu: () -> Void
    let onDragBegan: (CGPoint) -> Void
    let onDragMoved: (CGPoint) -> Void
    let onDragEnded: () -> Void

    var body: some View {
        let size = settings.scale.pointSize

        ZStack(alignment: .topTrailing) {
            // Drop highlight ring when dragging a sprite file over the pet
            if viewModel.isDropTargeted {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                    )
                    .frame(width: size, height: size)
            }

            if let image = viewModel.currentFrameImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .scaleEffect(viewModel.isHovering ? 1.05 : 1.0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.72), value: viewModel.isHovering)
            }

            // Compact Codex-style status badge
            if store.runningCount > 0 {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(red: 0.24, green: 0.62, blue: 1.0))
                        .frame(width: 7, height: 7)
                    Text("\(store.runningCount)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(Color(white: 0.10, opacity: 0.88))
                        .overlay(Capsule().stroke(Color(red: 0.24, green: 0.62, blue: 1.0).opacity(0.65), lineWidth: 1))
                )
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                .offset(x: -4, y: 6)
            } else if store.finishedCount > 0 {
                Circle()
                    .fill(Color(red: 0.19, green: 0.85, blue: 0.48))
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color(white: 0.10, opacity: 0.9), lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .offset(x: -10, y: 10)
            } else if store.waitingCount > 0 {
                Circle()
                    .fill(Color(red: 0.98, green: 0.70, blue: 0.24))
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color(white: 0.10, opacity: 0.9), lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .offset(x: -10, y: 10)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .onHover { hovering in
            viewModel.isHovering = hovering
            viewModel.updateAnimationStateFromChats()
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if !viewModel.isDragging {
                        viewModel.isDragging = true
                        viewModel.didDrag = false
                        viewModel.dragStartMouse = mouse
                        onDragBegan(mouse)
                        return
                    }
                    let distance = hypot(mouse.x - viewModel.dragStartMouse.x, mouse.y - viewModel.dragStartMouse.y)
                    if distance > 4 {
                        viewModel.didDrag = true
                        onDragMoved(mouse)
                    }
                }
                .onEnded { _ in
                    if viewModel.didDrag {
                        onDragEnded()
                    } else {
                        viewModel.triggerWave(duration: 0.9)
                        onToggleMenu()
                    }
                    viewModel.isDragging = false
                    viewModel.didDrag = false
                }
        )
        .onDrop(of: [.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    viewModel.loadSprite(from: url.path)
                }
            }
            return true
        }
        .help("\(viewModel.spriteSheet.displayName) — Click for chats, drag to move, drop a Codex sprite sheet to change")
    }
}

// MARK: - Retractable Chat Menu View

struct RetractableChatMenuView: View {
    @ObservedObject var viewModel: PetViewModel
    @ObservedObject var store: ConversationStore
    @ObservedObject var settings: PetSettings
    let onSelectConversation: (ChatConversation) -> Void
    let onPickSpriteFile: () -> Void
    let onPickSpriteFolder: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.10))

            if let message = viewModel.spriteLoadMessage {
                Text(message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(red: 0.65, green: 0.85, blue: 1.0))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.16))
            }

            if store.runningConversations.isEmpty && store.recentConversations.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !store.runningConversations.isEmpty {
                            sectionHeader("RUNNING", count: store.runningConversations.count, tint: Color(red: 0.24, green: 0.62, blue: 1.0))
                            ForEach(store.runningConversations) { chat in
                                conversationGroup(chat)
                            }
                        }

                        if !store.recentConversations.isEmpty {
                            let waitingList = store.recentConversations.filter { $0.status == .waiting }
                            let doneList = store.recentConversations.filter { $0.status == .done }
                            let idleList = store.recentConversations.filter { $0.status == .idle }

                            if !waitingList.isEmpty {
                                sectionHeader("WAITING", count: waitingList.count, tint: Color(red: 0.98, green: 0.70, blue: 0.24))
                                    .padding(.top, store.runningConversations.isEmpty ? 0 : 6)
                                ForEach(waitingList) { chat in
                                    conversationGroup(chat)
                                }
                            }

                            if !doneList.isEmpty {
                                sectionHeader("DONE", count: doneList.count, tint: Color(red: 0.19, green: 0.85, blue: 0.48))
                                    .padding(.top, (store.runningConversations.isEmpty && waitingList.isEmpty) ? 0 : 6)
                                ForEach(doneList) { chat in
                                    conversationGroup(chat)
                                }
                            }

                            if !idleList.isEmpty {
                                sectionHeader("RECENT", count: idleList.count, tint: Color.white.opacity(0.45))
                                    .padding(.top, (store.runningConversations.isEmpty && waitingList.isEmpty && doneList.isEmpty) ? 0 : 6)
                                ForEach(idleList) { chat in
                                    conversationGroup(chat)
                                }
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 280)
            }

            Divider().background(Color.white.opacity(0.10))
            footer
        }
        .frame(width: 300)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.09, green: 0.10, blue: 0.13, opacity: 0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 18, x: 0, y: 10)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.spriteSheet.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(summaryText)
                    .font(.system(size: 11))
                    .foregroundColor(Color.white.opacity(0.60))
            }

            Spacer()

            Menu {
                Button("Choose Sprite Sheet (.webp/.png)…") { onPickSpriteFile() }
                Button("Choose pet.json Folder…") { onPickSpriteFolder() }
                Divider()
                Button("Reset to Astro Buddy") { viewModel.resetToBuiltIn() }
                Divider()
                ForEach(PetScale.allCases, id: \.rawValue) { scale in
                    Button(action: { settings.scale = scale }) {
                        if settings.scale == scale {
                            Text("✓ \(scale.displayName)")
                        } else {
                            Text("    \(scale.displayName)")
                        }
                    }
                }
            } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Change sprite or size")

            Button(action: { store.refresh() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Refresh conversations")

            Button(action: onCollapse) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Collapse menu")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func conversationGroup(_ chat: ChatConversation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ConversationRow(
                conversation: chat,
                isHovering: viewModel.hoveredConversationID == chat.id,
                onHoverChange: { hovering in
                    if hovering {
                        viewModel.hoveredConversationID = chat.id
                    } else if viewModel.hoveredConversationID == chat.id {
                        viewModel.hoveredConversationID = nil
                    }
                },
                onTap: { onSelectConversation(chat) }
            )
            .id("\(chat.id)-\(chat.status.rawValue)-\(chat.source.rawValue)")

            if !chat.sideQuestions.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(chat.sideQuestions.prefix(4)) { side in
                        HStack(spacing: 6) {
                            Rectangle()
                                .fill(Color.white.opacity(0.16))
                                .frame(width: 2)
                                .padding(.vertical, 4)
                            ConversationRow(
                                conversation: side,
                                isHovering: viewModel.hoveredConversationID == side.id,
                                onHoverChange: { hovering in
                                    if hovering {
                                        viewModel.hoveredConversationID = side.id
                                    } else if viewModel.hoveredConversationID == side.id {
                                        viewModel.hoveredConversationID = nil
                                    }
                                },
                                onTap: { onSelectConversation(side) }
                            )
                            .id("\(side.id)-\(side.status.rawValue)-side")
                        }
                        .padding(.leading, 12)
                    }
                }
            }
        }
    }

    private var summaryText: String {
        if let err = store.lastError { return err }
        let running = store.runningCount
        let waiting = store.waitingCount
        let done = store.doneCount
        if running == 0 && waiting == 0 && done == 0 {
            return "All quiet"
        }
        var parts: [String] = []
        if running > 0 { parts.append("\(running) running") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if done > 0 { parts.append("\(done) done") }
        return parts.joined(separator: " · ")
    }

    private func sectionHeader(_ title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundColor(Color.white.opacity(0.55))
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(Color.white.opacity(0.40))
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 20))
                .foregroundColor(Color.white.opacity(0.35))
            Text("No active Antigravity chats")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var footer: some View {
        HStack {
            Text("Drop .webp/.png or pet.json folder on pet")
                .font(.system(size: 10))
                .foregroundColor(Color.white.opacity(0.42))
            Spacer()
            Text(viewModel.spriteSheet.spec.version.rawValue.uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.45))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct ConversationRow: View {
    let conversation: ChatConversation
    let isHovering: Bool
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 9) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: conversation.status == .running ? statusColor.opacity(0.8) : .clear, radius: 4)

                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.displayTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(conversation.sourceLabel)
                            .font(.system(size: 10))
                            .foregroundColor(Color.white.opacity(0.45))
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 10))
                            .foregroundColor(Color.white.opacity(0.30))
                        Text(statusLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(statusColor.opacity(0.9))
                    }
                }

                Spacer()

                Text(conversation.relativeTimeString)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.42))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isHovering ? Color.white.opacity(0.11) : Color.white.opacity(0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { onHoverChange($0) }
    }

    private var statusColor: Color {
        switch conversation.status {
        case .running: return Color(red: 0.24, green: 0.62, blue: 1.0)
        case .waiting: return Color(red: 0.98, green: 0.70, blue: 0.24)
        case .done: return Color(red: 0.19, green: 0.85, blue: 0.48)
        case .idle: return Color.white.opacity(0.35)
        }
    }

    private var statusLabel: String {
        switch conversation.status {
        case .running: return "Running"
        case .waiting: return "Waiting"
        case .done: return "Done"
        case .idle: return "Idle"
        }
    }
}
