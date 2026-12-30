import AppKit
import CoreGraphics
import ImageIO

/// Loaded Codex Pets sprite atlas with pre-sliced animation frames per row.
struct LoadedSpriteSheet {
    let displayName: String
    let spec: SpriteSheetSpec
    let sourcePath: String?
    private let rows: [[NSImage]]

    init(displayName: String, spec: SpriteSheetSpec, sourcePath: String?, rows: [[NSImage]]) {
        self.displayName = displayName
        self.spec = spec
        self.sourcePath = sourcePath
        self.rows = rows
    }

    func frames(for state: PetAnimationState) -> [NSImage] {
        let idx = state.rawValue
        if idx < rows.count && !rows[idx].isEmpty {
            return rows[idx]
        }
        // Graceful fallback to idle row
        if let first = rows.first, !first.isEmpty {
            return first
        }
        return []
    }
}

enum SpriteEngine {
    static let spritesDirectory: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("AntigravityPets/Sprites", isDirectory: true)
    }()

    static func ensureSpritesDirectory() {
        try? FileManager.default.createDirectory(at: spritesDirectory, withIntermediateDirectories: true)
    }

    /// Copies a sprite file or `pet.json` package folder into the app's persistent Sprites folder
    /// so the user can safely delete the original file from Downloads.
    static func importCopy(from sourcePath: String) -> String {
        ensureSpritesDirectory()
        let fm = FileManager.default
        let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
        let destDir = spritesDirectory.standardizedFileURL

        // Already inside our Sprites folder — no need to copy again
        if sourceURL.path.hasPrefix(destDir.path + "/") || sourceURL.path == destDir.path {
            return sourceURL.path
        }

        let destURL = destDir.appendingPathComponent(sourceURL.lastPathComponent)
        do {
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            return destURL.path
        } catch {
            // Fall back to original path if copying fails
            return sourceURL.path
        }
    }

    /// Loads either a `pet.json` package directory or a raw WebP/PNG sprite sheet file.
    static func load(from path: String) -> Result<LoadedSpriteSheet, Error> {
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failure(NSError(domain: "SpriteEngine", code: 404, userInfo: [NSLocalizedDescriptionKey: "Sprite file or folder not found: \(path)"]))
        }

        var manifest: PetManifest?
        let imageURL: URL

        if isDir.boolValue {
            let manifestURL = url.appendingPathComponent("pet.json")
            if let data = try? Data(contentsOf: manifestURL) {
                manifest = try? JSONDecoder().decode(PetManifest.self, from: data)
            }

            if let declared = manifest?.spritesheetPath, !declared.isEmpty {
                imageURL = url.appendingPathComponent(declared)
            } else if FileManager.default.fileExists(atPath: url.appendingPathComponent("spritesheet.webp").path) {
                imageURL = url.appendingPathComponent("spritesheet.webp")
            } else if FileManager.default.fileExists(atPath: url.appendingPathComponent("spritesheet.png").path) {
                imageURL = url.appendingPathComponent("spritesheet.png")
            } else {
                // Pick first webp/png inside the folder
                let contents = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                if let found = contents.first(where: { ["webp", "png"].contains($0.pathExtension.lowercased()) }) {
                    imageURL = found
                } else {
                    return .failure(NSError(domain: "SpriteEngine", code: 400, userInfo: [NSLocalizedDescriptionKey: "No spritesheet (.webp/.png) found in \(url.lastPathComponent)"]))
                }
            }
        } else {
            imageURL = url
            // Check sibling pet.json if present
            let siblingManifest = url.deletingLastPathComponent().appendingPathComponent("pet.json")
            if let data = try? Data(contentsOf: siblingManifest) {
                manifest = try? JSONDecoder().decode(PetManifest.self, from: data)
            }
        }

        guard let cgImage = decodeImage(at: imageURL) else {
            return .failure(NSError(domain: "SpriteEngine", code: 415, userInfo: [NSLocalizedDescriptionKey: "Unable to decode image at \(imageURL.lastPathComponent)"]))
        }

        let spec = SpriteSheetSpec.infer(width: cgImage.width, height: cgImage.height, manifest: manifest)
        let slicedRows = slice(image: cgImage, spec: spec)
        let name = manifest?.displayName ?? url.deletingPathExtension().lastPathComponent
        return .success(LoadedSpriteSheet(displayName: name, spec: spec, sourcePath: url.path, rows: slicedRows))
    }

    static func decodeImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Slices a sprite atlas into rows of NSImage frames, dropping blank trailing cells.
    static func slice(image: CGImage, spec: SpriteSheetSpec) -> [[NSImage]] {
        let cellW = image.width / max(1, spec.columns)
        let cellH = image.height / max(1, spec.rows)
        guard cellW > 0, cellH > 0 else { return [] }

        var allRows: [[NSImage]] = []
        allRows.reserveCapacity(spec.rows)

        for row in 0..<spec.rows {
            var frames: [NSImage] = []
            for col in 0..<spec.columns {
                let rect = CGRect(x: col * cellW, y: row * cellH, width: cellW, height: cellH)
                guard let cropped = image.cropping(to: rect) else { continue }
                if hasVisiblePixels(cropped) {
                    let nsImage = NSImage(cgImage: cropped, size: NSSize(width: cellW, height: cellH))
                    frames.append(nsImage)
                }
            }
            allRows.append(frames)
        }
        return allRows
    }

    /// Fast sampled alpha check so blank padding cells in Codex sprite sheets are skipped.
    static func hasVisiblePixels(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }

        let bytesPerRow = 4 * width
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return true
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let step = max(1, min(width, height) / 24)
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let alpha = pixels[y * bytesPerRow + x * 4 + 3]
                if alpha > 8 { return true }
                x += step
            }
            y += step
        }
        return false
    }

    /// Built-in cute pixel/vector desktop buddy following the 8x9 Codex Pets row layout.
    static func makeBuiltInDefault() -> LoadedSpriteSheet {
        let cols = 8
        let rows = 9
        let cellW = 192
        let cellH = 208
        let spec = SpriteSheetSpec(columns: cols, rows: rows, version: .v1, cellWidth: cellW, cellHeight: cellH)

        var sliced: [[NSImage]] = []
        for row in 0..<rows {
            let state = PetAnimationState(rawValue: row) ?? .idle
            var frames: [NSImage] = []
            for col in 0..<6 {
                frames.append(renderBuiltInFrame(state: state, frame: col, size: NSSize(width: cellW, height: cellH)))
            }
            sliced.append(frames)
        }

        return LoadedSpriteSheet(displayName: "Astro Buddy (Built-in)", spec: spec, sourcePath: nil, rows: sliced)
    }

    private static func renderBuiltInFrame(state: PetAnimationState, frame: Int, size: NSSize) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }

        let phase = CGFloat(frame) / 6.0 * .pi * 2.0
        var bounceY: CGFloat = sin(phase) * 5.0
        var tilt: CGFloat = 0
        var stretchX: CGFloat = 1.0
        var stretchY: CGFloat = 1.0
        var eyeOffsetX: CGFloat = 0
        var eyeOffsetY: CGFloat = 0
        var bodyColor = NSColor(calibratedRed: 0.24, green: 0.56, blue: 0.98, alpha: 1.0)
        var bellyColor = NSColor(calibratedRed: 0.72, green: 0.87, blue: 1.0, alpha: 1.0)
        var showSpark = false
        var showWave = false
        var showDots = false
        var showXEyes = false

        switch state {
        case .idle:
            bounceY = sin(phase) * 4.0
            stretchY = 1.0 + sin(phase) * 0.03
            stretchX = 1.0 - sin(phase) * 0.02
        case .runningRight:
            bounceY = abs(sin(phase * 1.5)) * 12.0
            tilt = -0.10
            eyeOffsetX = 6
            bodyColor = NSColor(calibratedRed: 0.16, green: 0.76, blue: 0.52, alpha: 1.0)
            bellyColor = NSColor(calibratedRed: 0.72, green: 0.97, blue: 0.86, alpha: 1.0)
            showSpark = true
        case .runningLeft:
            bounceY = abs(sin(phase * 1.5)) * 12.0
            tilt = 0.10
            eyeOffsetX = -6
            bodyColor = NSColor(calibratedRed: 0.16, green: 0.76, blue: 0.52, alpha: 1.0)
            bellyColor = NSColor(calibratedRed: 0.72, green: 0.97, blue: 0.86, alpha: 1.0)
            showSpark = true
        case .waving:
            bounceY = sin(phase) * 6.0
            tilt = sin(phase) * 0.08
            showWave = true
        case .jumping:
            bounceY = abs(sin(phase)) * 28.0
            stretchY = 1.0 + sin(phase) * 0.10
            stretchX = 1.0 - sin(phase) * 0.06
            showSpark = true
        case .failed:
            bounceY = -2
            tilt = sin(phase * 2) * 0.04
            bodyColor = NSColor(calibratedRed: 0.92, green: 0.34, blue: 0.36, alpha: 1.0)
            bellyColor = NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.80, alpha: 1.0)
            showXEyes = true
        case .waiting:
            bounceY = sin(phase * 0.5) * 3.0
            eyeOffsetY = 2
            bodyColor = NSColor(calibratedRed: 0.95, green: 0.64, blue: 0.22, alpha: 1.0)
            bellyColor = NSColor(calibratedRed: 1.0, green: 0.91, blue: 0.74, alpha: 1.0)
            showDots = true
        }

        // Ground shadow
        let shadowScale = max(0.65, 1.0 - bounceY / 80.0)
        NSColor.black.withAlphaComponent(0.24 * shadowScale).setFill()
        let shadowRect = NSRect(
            x: (size.width - 96 * shadowScale) / 2,
            y: 16,
            width: 96 * shadowScale,
            height: 18 * shadowScale
        )
        NSBezierPath(ovalIn: shadowRect).fill()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
        ctx.saveGState()
        let pivotX = size.width / 2
        let pivotY = 54 + bounceY
        ctx.translateBy(x: pivotX, y: pivotY)
        ctx.rotate(by: tilt)
        ctx.scaleBy(x: stretchX, y: stretchY)

        // Little feet
        let footSwing = (state == .runningRight || state == .runningLeft) ? sin(phase * 1.5) * 10 : 0
        NSColor(calibratedRed: 0.14, green: 0.18, blue: 0.28, alpha: 1.0).setFill()
        NSBezierPath(roundedRect: NSRect(x: -36 + footSwing, y: -30, width: 26, height: 18), xRadius: 9, yRadius: 9).fill()
        NSBezierPath(roundedRect: NSRect(x: 10 - footSwing, y: -30, width: 26, height: 18), xRadius: 9, yRadius: 9).fill()

        // Antenna / sprout
        NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.30, alpha: 1.0).setStroke()
        let antenna = NSBezierPath()
        antenna.lineWidth = 5
        antenna.lineCapStyle = .round
        antenna.move(to: NSPoint(x: 0, y: 74))
        antenna.curve(to: NSPoint(x: sin(phase) * 6, y: 102), controlPoint1: NSPoint(x: -4, y: 88), controlPoint2: NSPoint(x: 6, y: 92))
        antenna.stroke()

        let glowColor = showSpark ? NSColor.systemYellow : NSColor.white
        glowColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: sin(phase) * 6 - 9, y: 96, width: 18, height: 18)).fill()

        // Body outline & fill (soft rounded squircle buddy)
        let bodyRect = NSRect(x: -54, y: -18, width: 108, height: 96)
        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 44, yRadius: 40)
        bodyColor.setFill()
        bodyPath.fill()

        NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.25, alpha: 0.85).setStroke()
        bodyPath.lineWidth = 4.5
        bodyPath.stroke()

        // Belly highlight
        bellyColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: -36, y: -6, width: 72, height: 50)).fill()

        // Face visor
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.92).setFill()
        let visor = NSBezierPath(roundedRect: NSRect(x: -38, y: 18, width: 76, height: 40), xRadius: 16, yRadius: 16)
        visor.fill()

        // Eyes
        let blink = (state == .idle || state == .waiting) && frame == 5
        if showXEyes {
            NSColor.white.setStroke()
            let drawX = { (cx: CGFloat, cy: CGFloat) in
                let p = NSBezierPath()
                p.lineWidth = 4
                p.lineCapStyle = .round
                p.move(to: NSPoint(x: cx - 6, y: cy - 6))
                p.line(to: NSPoint(x: cx + 6, y: cy + 6))
                p.move(to: NSPoint(x: cx + 6, y: cy - 6))
                p.line(to: NSPoint(x: cx - 6, y: cy + 6))
                p.stroke()
            }
            drawX(-16, 38)
            drawX(16, 38)
        } else if blink {
            NSColor.white.setStroke()
            let drawBlink = { (cx: CGFloat) in
                let p = NSBezierPath()
                p.lineWidth = 4
                p.lineCapStyle = .round
                p.move(to: NSPoint(x: cx - 7, y: 38))
                p.line(to: NSPoint(x: cx + 7, y: 38))
                p.stroke()
            }
            drawBlink(-16 + eyeOffsetX)
            drawBlink(16 + eyeOffsetX)
        } else {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: -23 + eyeOffsetX, y: 30 + eyeOffsetY, width: 14, height: 18)).fill()
            NSBezierPath(ovalIn: NSRect(x: 9 + eyeOffsetX, y: 30 + eyeOffsetY, width: 14, height: 18)).fill()

            NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: NSRect(x: -18 + eyeOffsetX, y: 34 + eyeOffsetY, width: 7, height: 9)).fill()
            NSBezierPath(ovalIn: NSRect(x: 14 + eyeOffsetX, y: 34 + eyeOffsetY, width: 7, height: 9)).fill()
        }

        // Waving arm
        if showWave {
            let waveAngle = sin(phase * 2) * 14
            bodyColor.setFill()
            let armRect = NSRect(x: 48, y: 24 + waveAngle * 0.6, width: 22, height: 22)
            let armPath = NSBezierPath(ovalIn: armRect)
            armPath.fill()
            NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.25, alpha: 0.85).setStroke()
            armPath.lineWidth = 4
            armPath.stroke()
        }

        // Sparkle for running / jumping
        if showSpark {
            NSColor(calibratedRed: 1.0, green: 0.90, blue: 0.30, alpha: 0.95).setFill()
            let sx: CGFloat = 58
            let sy: CGFloat = 78 + sin(phase * 2) * 6
            let star = NSBezierPath()
            star.move(to: NSPoint(x: sx, y: sy + 11))
            star.line(to: NSPoint(x: sx + 3.5, y: sy + 3.5))
            star.line(to: NSPoint(x: sx + 11, y: sy))
            star.line(to: NSPoint(x: sx + 3.5, y: sy - 3.5))
            star.line(to: NSPoint(x: sx, y: sy - 11))
            star.line(to: NSPoint(x: sx - 3.5, y: sy - 3.5))
            star.line(to: NSPoint(x: sx - 11, y: sy))
            star.line(to: NSPoint(x: sx - 3.5, y: sy + 3.5))
            star.close()
            star.fill()
        }

        // Thinking bubble dots when waiting
        if showDots {
            NSColor.white.withAlphaComponent(0.95).setFill()
            NSBezierPath(roundedRect: NSRect(x: 24, y: 84, width: 52, height: 28), xRadius: 14, yRadius: 14).fill()
            NSColor(calibratedRed: 0.15, green: 0.18, blue: 0.25, alpha: 0.7).setStroke()
            let bubble = NSBezierPath(roundedRect: NSRect(x: 24, y: 84, width: 52, height: 28), xRadius: 14, yRadius: 14)
            bubble.lineWidth = 2.5
            bubble.stroke()

            for i in 0..<3 {
                let active = (frame % 3) == i
                NSColor(calibratedRed: 0.20, green: 0.24, blue: 0.34, alpha: active ? 1.0 : 0.35).setFill()
                let r: CGFloat = active ? 4.5 : 3.5
                NSBezierPath(ovalIn: NSRect(x: 36 + CGFloat(i) * 14 - r, y: 98 - r, width: r * 2, height: r * 2)).fill()
            }
        }

        ctx.restoreGState()
        return image
    }
}
