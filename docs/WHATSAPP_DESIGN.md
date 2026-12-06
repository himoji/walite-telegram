# TG-WA: local WhatsApp layer — design note

Goal: WhatsApp chats, contacts and messages show up inside the Telegram for macOS UI,
behind a Settings toggle, with **nothing** passing through Telegram's servers.

## Moving parts

```
walite-core (Go, whatsmeow)  ──stdio JSON lines──▶  WhatsAppBridge (Swift package, app process)
   writes $WALITE_DIR/msgs.db  ◀──read-only SQLite──      │
                                                          ▼  postbox.transaction { … }
                                                     Postbox (local DB of the TG account)
                                                          ▼
                                     ChatListUI / ChatUI render WA peers like any other
```

- **Sidecar**: WALite's `walite-core`, built from `core/` of [walite](https://github.com/himoji/walite) by
  `whatsapp/build-sidecar.sh` (WALite repo is only read). Copied into
  `TG-WA.app/Contents/MacOS/` by a build phase. Data dir
  `WALITE_DIR=~/Library/Application Support/TG-WA/whatsapp` → a separate linked device
  from WALite. Protocol: [walite docs/protocol.md](https://github.com/himoji/walite/blob/main/docs/protocol.md) (copy: `walite-protocol.md`).
- **Bridge** (`packages/WhatsAppBridge`): owns the sidecar process, reads `msgs.db`
  read-only for bulk import (and to resolve the rowid of live messages), and writes
  peers/messages into Postbox.

## Mapping

| WhatsApp | Postbox |
|---|---|
| user JID (`…@s.whatsapp.net`, `…@lid`) | `TelegramUser`, `PeerId` namespace **4** (`Namespaces.Peer.WhatsAppUser`), `accessHash = nil` |
| group JID (`…@g.us`) | `TelegramGroup`, namespace **5** (`Namespaces.Peer.WhatsAppGroup`) |
| `PeerId.Id` | autoincrement id from the bridge's own `bridge.sqlite` (`jid → id`), stable across runs |
| message | `StoreMessage`, `MessageId.namespace = Namespaces.Message.Local`, `id = msgs.rowid` (stable, unique per DB) |
| `fromMe` | no `Incoming` flag; else `[.Incoming]` |
| group sender | `authorId` = WA user peer of the sender |
| `chats.unread` | `transaction.resetIncomingReadStates` for the peer |
| chat in list | `updatePeerChatListInclusion(.ifHasMessagesOrOneOf(groupId: .root, …))` |

`Local` is used because unread accounting only runs for `chatMessagesNamespaces`
(Cloud, Local, SecretIncoming). No history holes are created for WA peers, so
TelegramCore never tries `messages.getHistory` for them; the bridge imports everything
`msgs.db` has (the phone's history sync fills it after linking).

## "WhatsApp" folder

Telegram folders (`ChatListFilter`) are server-synced, so the WhatsApp folder is
**synthetic and app-side only**: `chatListFilterPreferences` (InAppSettings) appends a
`.filter(id: 0x5741 /* "WA" */, title: "WhatsApp", …)` tab when the layer is enabled,
and `chatListFilterPredicate` (TelegramUtils) maps that id to a predicate that
includes peers whose namespace is WA. It is never written to Postbox's filter list, so
`ManagedSynchronizeChatListFilters` never sees it. WA chats also appear in "All Chats".

## Keeping TelegramCore off the network for WA peers

Two layers, copying the SecretChat precedent:

1. **Gate at the type-based helpers** (`ApiUtils.swift`): `apiInputPeer`,
   `forceApiInputPeer`, `apiInputUser`, `apiInputChannel`, `apiInputPeerOrSelf` return
   `nil` for WA namespaces. Almost every network path already bails on `nil`.
2. **Explicit guards** where `nil` would mean retry-forever or an op enqueued on
   the server queue: read-state sync (validate + push), cached peer data,
   typing (`ManagedLocalInputActivities`), notification settings push, draft sync,
   pinned-chat sync, grouped-peers (folder) sync, remove-chat op, story stats and
   can-send lookups in `AccountViewTracker`, `updatedRemotePeer`. Sending is failed
   locally by `PendingMessageManager` for M2 (no input peer); M3 routes it to the sidecar.

All guards use one predicate, `PeerId.isWhatsApp`, so `grep isWhatsApp` lists every
integration point.

## Toggle and login

Settings → **WhatsApp**: on/off switch (`FastSettings`, UserDefaults), link status,
QR code (rendered from the sidecar's `qr` event), Log out.
- On: start sidecar, bulk import, follow live events.
- Off: stop sidecar, set every WA peer's chat-list inclusion to `.notIncluded` (data
  kept; turning on again re-includes). The synthetic folder disappears.

## Lifecycle

Started from `AccountContext.deferredStartup()` when enabled, stopped in
`AccountContext.cleanup()`. One bridge per authorized TG account (single account
assumed for M2).

## Milestones

- M2 (this): read-only — chats, contacts, groups, text + captions, media placeholders,
  unread counts, live incoming messages, QR link, toggle, folder.
- M3: send (text, reply, reaction) via `send`/`react` commands; read receipts via
  `read`; media download through `media` → `TelegramMediaFile` with a local resource.

## Fragility

Touches upstream code in: TelegramCore (ApiUtils + guard sites + 2 namespace
constants), InAppSettings (`ChatListFilterPreferences`), TelegramUtils
(`ChatListFilterPredicate`), SettingsUI (one row), the app target (lifecycle hooks,
build phase), and `Telegram.xcodeproj` (package + build phase). A Telegram-iOS
submodule bump can move any guard site; `grep -rn isWhatsApp` is the checklist.

## Working on this fork

Submodules still point at upstream; fork edits inside them (TelegramCore guards,
Xcode 27 package tweaks, Sparkle deployment target) are kept as `patches/*.patch`.
After cloning: `git submodule update --init --recursive`, then `./apply.sh` from this repo.
To refresh a patch after editing a submodule: `git -C submodules/telegram-ios diff > patches/submodules/telegram-ios.patch`.
