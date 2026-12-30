# Antigravity Pets

A lightweight native macOS floating companion for **Antigravity** and **Antigravity IDE**, inspired by Codex Pets and compatible with sprite sheets from `https://codex-pets.net`.

## Features

- **Always-on-top floating pet** with smooth 1:1 dragging that lives in the menu bar (no Dock icon). Automatically shows when **Antigravity** (`com.google.antigravity`) or **Antigravity IDE** (`com.google.antigravity-ide`) is running and quits when both close (toggleable from the menu bar).
- **Retractable chat menu** — click the pet (without dragging) to view all chats updated in the last **24 hours**, read live and read-only from `~/.gemini/antigravity/conversation_summaries.db`.
- **Distinct chat states**:
  - **Running** (blue dot / running animation): actively working
  - **Waiting** (amber dot / waiting animation): unanswered `ask_question` prompt (e.g. multiple-choice / input box)
  - **Done** (green dot / jumping celebration): just finished running (shown for 30s or until clicked)
  - **Idle** (gray dot / idle animation): quiet chats from the last 24 hours
- **Side-question submenu** — detects Antigravity IDE side-question chats from `conversation_parents` updated within the last **1 hour**, displays them indented beneath their parent chat as **`Antigravity IDE - Side Question`**, and sorts parents by their latest activity including children while keeping the parent's own timestamp.
- **Antigravity vs. Antigravity IDE tracking** — tracks which app was frontmost when you sent a message so each chat shows its source (`Antigravity` or `Antigravity IDE`) and clicking it brings the right app to the foreground.
- **Codex Pets sprite sheet support**:
  - **V1**: `8×9` grid (`1536×1872`, `192×208` cells)
  - **V2**: `8×11` grid (`1536×2288`, `192×208` cells)
  - Transparent `.webp` or `.png` sprite sheets, or a folder containing `pet.json` + spritesheet
  - Drag and drop a sprite file or package folder directly onto the pet, or pick one from the menu bar / popover sparkles button
  - Automatically copies imported sprites to `~/Library/Application Support/AntigravityPets/Sprites/` so you can safely delete originals from `~/Downloads`
- **Built-in starter pet (`Astro Buddy`)** so it works immediately with no external assets.
- **Menu bar icon** (pawprint) for quick access to size (`Small` / `Medium` / `Large`), sprite selection, quit-on-close toggle, refresh, and quit.

## Build & Run

Requires macOS 13+ with Swift (`swiftc` from Xcode Command Line Tools). No external dependencies or package managers needed.

```bash
chmod +x build.sh
./build.sh
open build/AntigravityPets.app
```

## Auto-Open & Auto-Close with Antigravity (Optional)

To have **Antigravity Pets** launch automatically whenever **Antigravity** or **Antigravity IDE** opens (and shut down automatically when both close):

```bash
chmod +x install-autolaunch.sh launcher.sh
./install-autolaunch.sh
```

This installs a lightweight macOS LaunchAgent (`~/Library/LaunchAgents/com.local.antigravity-pets-macos-launcher.plist`) pointing to this repo's `launcher.sh`, which checks every 5 seconds for either `/Applications/Antigravity.app` or `/Applications/Antigravity IDE.app`.

To disable and remove it:

```bash
./install-autolaunch.sh --uninstall
```

## Using Sprites from `codex-pets.net`

1. Download a pet package (folder with `pet.json` + `spritesheet.webp`/`.png`) or just its sprite sheet image (`.webp` / `.png`).
2. Either **drag & drop** it directly onto the floating pet, or click the pawprint icon in your menu bar → **Choose Sprite Sheet (.webp/.png)…** / **Choose pet.json Folder…**.

The sprite is copied into `~/Library/Application Support/AntigravityPets/Sprites/`, so it survives app rebuilds and deleting the original download.

### Where to Find `.webp` Sprites

- [codex-pets.net](https://codex-pets.net/) — Community gallery for browsing and downloading custom pet packages (`pet.json` + `spritesheet.webp`).
- [codexpets.org](https://codexpets.org/) — Sprite sheet previewer, animation inspector, and package checker.
- [codingpets.dev](https://www.codingpets.dev/) — Custom Codex pets gallery and generator.

### Core Row Mapping

| Row | State | Trigger |
| --- | --- | --- |
| 0 | Idle | No running, waiting, or just-finished chats |
| 1 | Running | At least one chat or side question is actively running |
| 3 | Waving | Hovering or clicking the pet |
| 4 | Jumping | Celebration for 4.5s when a chat or side question finishes |
| 5 | Failed | Error loading a custom sprite |
| 6 | Waiting | Pending `ask_question` prompt or active done badge |

## Run Tests

```bash
swiftc -swift-version 5 -framework AppKit -framework CoreGraphics -framework ImageIO -lsqlite3 \
  Sources/Models.swift Sources/ConversationStore.swift Sources/SpriteEngine.swift Tests/run_tests.swift \
  -o build/run_tests && ./build/run_tests
```

## Notes

- Neither Antigravity nor Antigravity IDE currently exposes a public deep-link URL or RPC to jump to a specific `conversation_id`, so clicking a chat brings the associated app to the foreground.
- All conversation data is read locally in SQLite read-only mode; nothing is sent over the network.
