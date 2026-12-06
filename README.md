# walite-telegram

Your WhatsApp chats inside Telegram for Mac.

![How it works](docs/how-it-works.svg)

## What you get

- WhatsApp chats in the same chat list as your Telegram chats, with a WhatsApp badge.
- Read and reply, including photos, videos, files and voice messages.
- AI assistants can read the chats you allow, and nothing else.
- Your WhatsApp data stays in local files on your Mac. Telegram's servers are not involved.

## Try it

1. Get Telegram for Mac at the base commit: `git clone https://github.com/TelegramMessenger/telegram-macos && cd telegram-macos && git checkout 7b3a0836 && git submodule update --init --recursive`
2. In this repo, run `./apply.sh /path/to/telegram-macos --with-xcode27 --with-branding`.
3. Build the sidecar: `git clone https://github.com/himoji/walite`, then in the Telegram checkout run `WALITE_SRC=/path/to/walite sh whatsapp/build-sidecar.sh` (needs Go).
4. Copy `packages/ApiCredentials/LocalSecrets.swift.example` to `packages/ApiCredentials/Sources/ApiCredentials/LocalSecrets.swift` and put your Telegram API id and hash from my.telegram.org in it.
5. Open `Telegram.xcodeproj` in Xcode, set your signing team, and build.

## Heads up

Unofficial. Not affiliated with Telegram, WhatsApp or Meta. Unofficial WhatsApp clients can get accounts banned. Use at your own risk.

---

## For developers and AI agents

### What each patch contains

Base: `TelegramMessenger/telegram-macos` at `7b3a0836dc8f5e68be862ad1315791f9ee743863`. Submodule pins: `telegram-ios` at `fb0e62ba8a147f0821da6aa63c09da7d79a10111`, `Sparkle` at `48d0f5548afe94f1a11747e4c096a2b167eb58c2`.

- `patches/01-whatsapp.patch` (required, 55 files): new `packages/WhatsAppBridge`, `packages/AgentAccessUI`, `WhatsAppLayer.swift` (InAppSettings), `WhatsAppMediaResource.swift` (TelegramMediaResources), app hooks in `Telegram-Mac/packages-integration/hooks/`, the WhatsApp seams in ChatUI, ChatListUI, PeerInfoUI, SettingsUI, TelegramUtils, MessageUtils, InputDataUI and Localization, `Telegram.xcodeproj`, `whatsapp/build-sidecar.sh`, `tools/build.sh`, `LocalSecrets.swift.example`.
- `patches/02-build-xcode27.patch` (optional, 18 files): project file updates for Xcode 27 in `core-xprojects/*`, two submodule Xcode projects, and two `Package.swift` files.
- `patches/03-branding.patch` (optional, 18 files): bundle id, team id and API credentials source in `Config.swift`, `Info.plist`, entitlements, app icons, updater, `.gitignore`.
- `patches/submodules/telegram-ios.patch` (25 files): TelegramCore guards that keep WhatsApp peers off the network path, the namespace constants, the new `WhatsAppCoreHooks.swift`, and one TDLib header.
- `patches/submodules/Sparkle.patch` (1 file): project file change.

`apply.sh` checks the base commit, applies the chosen patches with `git apply --3way` (submodule patches with plain `git apply`), and skips any patch that is already applied.

### How the bridge works

- `WhatsAppBridge` (Swift, inside the app) spawns `walite-core` (Go, whatsmeow). It is a linked WhatsApp device with its own data dir under `~/Library/Application Support/TG-WA/whatsapp`.
- They talk over stdio JSON lines: commands go to stdin as `{"c": ...}`, events come from stdout as `{"t": ...}`.
- Bulk import and rowid lookups read `msgs.db` through a read-only SQLite connection.
- Each WhatsApp user and group becomes a Postbox peer in namespace 4 or 5. Messages are stored as Cloud messages with the `msgs.db` rowid as id. Threads use peer namespace 6 and are backed by `notes.db`.
- Send, reply, react, read and edit go out as sidecar commands. `PeerId.isWhatsApp` guards keep WhatsApp peers away from TelegramCore's network calls.
- Design notes are in `docs/`: `WHATSAPP_DESIGN.md` (the read-only layer), `WHATSAPP_M3_DESIGN.md` (send, media, threads), `walite-protocol.md` and `walite-msgs-schema.sql` (the protocol and schema).

### Agent mirror

- `AgentAccessUI` (Settings → Agent Access) writes `~/Library/Application Support/TG-WA/agent/agent-access.json`, the allowlist of WhatsApp chats and Telegram peers, and `tg-mirror.db`, a SQLite mirror of the allowlisted Telegram chats.
- `walite-mcp` (from `himoji/walite`) reads these files. Its `TGWA_AGENT_DIR` variable points at a non-default agent directory; the default is the path above.
- `walite-mcp` returns only allowlisted chats and never changes messages. Its only writes go to `notes.db`.
- The bridge keeps WhatsApp data in `~/Library/Application Support/TG-WA/whatsapp`, not walite's default. Start `walite-mcp` with `WALITE_DIR="$HOME/Library/Application Support/TG-WA/whatsapp"` so it reads the same database.

### Rebasing onto a newer upstream

Patches are plain `git diff --binary` output. Check out the new upstream commit and the new submodule pins, then run `git apply --3way --check` on each patch. Resolve any rejects by hand and regenerate the patches with `git diff --binary`. To find every guard site, grep for `isWhatsApp`.

### License

GPL-2.0, the same license as Telegram for macOS. See [LICENSE](LICENSE). `walite-core` is MIT and lives in its own repo, `himoji/walite`; it is not included here.
