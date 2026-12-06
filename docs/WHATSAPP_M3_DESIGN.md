# TG-WA M3: WhatsApp messages rendered natively by Telegram

Status: design. Builds on `docs/tgwa/WHATSAPP_DESIGN.md` (M2).
Abbreviations: `TC` = `submodules/telegram-ios/submodules/TelegramCore/Sources`, `PB` = `submodules/telegram-ios/submodules/Postbox/Sources`, `WB` = `packages/WhatsAppBridge/Sources/WhatsAppBridge`.

## 0. Structural change: imported rows move to `Namespaces.Message.Cloud`

M2 stores msgs.db rows as `Namespaces.Message.Local` with id = rowid. M3 stores them as `Namespaces.Message.Cloud` (`TC/SyncCore/SyncCore_Namespaces.swift:6`), id = rowid.

Why:
- App permission gates reject `Local`: reply `packages/MessageUtils/Sources/MessageUtils/MessagePermissions.swift:206`, edit `:268`, report `:413`; reactions `packages/ChatUI/Sources/ChatUI/ChatRowItem.swift:1074` requires `Cloud`.
- Removes the outgoing id collision: the composer stores `.Partial(peerId, Local)` (`TC/PendingMessages/EnqueueMessage.swift:1159`, `:1262`) which takes the next id from the per-(peer,namespace) counter (`PB/MessageHistoryMetadataTable.swift:427` `getNextMessageIdAndIncrement`, called at `PB/MessageHistoryTable.swift:433-434`). Explicit `.Id` stores never advance it (`:431-432`) and no API sets it. With rowids in `Cloud`, `Local` of a WA peer holds only pending messages, like Telegram; "sent" = the Local→Cloud rewrite Telegram already does (`TC/State/ApplyUpdateMessage.swift:246`, `:433`).
- Unread accounting still works (`Cloud` is a chat message namespace).

Costs: (1) migration — first M3 start deletes WA `Local` rows and re-imports (WP4). (2) Network pollers for `Cloud` ids (views `ChatController.swift:11385`, `:11396`, reactions `:11426`, `AccountViewTracker`) get nil from ApiUtils gates; WP1 also filters WA ids at each `AccountViewTracker` entry point.

Rejected: keep `Local` + high reserved id range (loses enqueueMessages features, still needs permission patches); a new pending namespace (wastes a slot, still needs patches).

## 1. Native content mapping (WP3 implements, WP4 wires)

`WhatsAppStore.selectMessages` (`WB/WhatsAppStore.swift:188`) reads extra columns (`docs/tgwa/walite-msgs-schema.sql`): `thumb, media, mime, duration, transcript, quoted_id, reactions, edited, revoked, forwarded, status, link_url, link_title, link_desc, link_thumb, mentions`, using `columns(of:)` (`:77`) to COALESCE missing ones.

Ids: `cloudId(row) = MessageId(peerId: chatPeer, namespace: Namespaces.Message.Cloud, id: Int32(row.rowId))`. WA media ids use private media namespaces `0x5741` (image/file), `0x5742` (webpage), `0x5743` (link-preview image), id = rowid (Telegram media namespaces end at 15, `SyncCore_Namespaces.swift:48-49`).

`StoreMessage(id: .Id(cloudId), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp:, flags:, tags:, globalTags: [], localTags: [], forwardInfo:, authorId:, text:, attributes:, media:)` (`PB/Message.swift:975`). Set `tags` like Telegram (`.photo`, `.video`, `.file`, `.voiceOrInstantVideo`, `.music`, `.webPage`) so shared-media tabs work.

### Text and entities
`TextEntitiesMessageAttribute(entities:)` (`TC/SyncCore/SyncCore_TextEntitiesMessageAttribute.swift:405`) of `MessageTextEntity(range:type:)` (`:103`):
- URLs/emails/phones: NSDataDetector over final text → `.Url` (`:79`), `.Email` (`:80`), `.PhoneNumber` (`:87`).
- WhatsApp markup `*b*`, `_i_`, `~s~`, ```code``` → `.Bold`, `.Italic`, `.Strikethrough`, `.Code`; strip markers, adjust ranges. UTF-16 ranges.
- Mentions JSON `{number: name}`: rewrite `@<number>` → `@<name>`; if bridge.sqlite has a peer for `<number>@s.whatsapp.net`, add `.TextMention(peerId:)` (`:86`). Never `.Mention` (network username resolve).

### Media resources
- Thumbs, link thumbs, avatars (already on disk): `LocalFileReferenceMediaResource(localFilePath:randomId:isUniquelyReferencedTemporaryFile: false, size: nil)` (`TC/SyncCore/SyncCore_CloudFileMediaResource.swift:564`), randomId = stable hash of path. Fetch routes to `fetchLocalFileResource` (`TC/State/Fetch.swift:136-137`, `:51-63`), which copies into mediaBox. INVARIANT: `isUniquelyReferencedTemporaryFile` never true (it moves walite's file).
- Full media: `WhatsAppMediaResource` fetched on demand (WP2, §2).
- Dimensions: walite stores none. Read thumb pixel size via `CGImageSourceCopyPropertiesAtIndex` (no decode); thumb rep uses it; full rep and `.Video`/`.ImageSize` scale it so long side = 1280. No thumb → 640×640.

### Per kind
| kind | Telegram media |
|---|---|
| image | `TelegramMediaImage(imageId: MediaId(0x5741,rowid), representations: [thumbRep, fullRep], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])` (`TC/SyncCore/SyncCore_TelegramMediaImage.swift:292`); reps `TelegramMediaImageRepresentation(dimensions:resource:progressiveSizes: [], immediateThumbnailData: nil)` (`:547`); thumbRep = local file, fullRep = `WhatsAppMediaResource`. Caption = text. |
| video | `TelegramMediaFile(fileId: MediaId(0x5741,rowid), partialReference: nil, resource: WhatsAppMediaResource, previewRepresentations: [thumbRep], videoThumbnails: [], immediateThumbnailData: nil, mimeType: mime, size: nil, attributes: […], alternativeRepresentations: [])` (`TC/SyncCore/SyncCore_TelegramMediaFile.swift:782`); `.Video(duration: Double(duration), size: dims, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)` (`:356`). |
| voice | file, `[.Audio(isVoice: true, duration: duration, title: nil, performer: nil, waveform: nil)]` (`:357`). |
| audio | `.Audio(isVoice: false, …)` + `.FileName(fileName:)` (`:352`). |
| document | `.FileName(fileName: fileName.isEmpty ? "file" : fileName)`, mime or `application/octet-stream`. |
| sticker | `[.Sticker(displayText: "", packReference: nil, maskData: nil), .ImageSize(size: 512×512)]` (`:353-354`), mime `image/webp`. |
| link preview (link_url set) | `TelegramMediaWebpage(webpageId: MediaId(0x5742,rowid), content: .Loaded(TelegramMediaWebpageLoadedContent(url: normalized, displayUrl: host+path, hash: 0, type: "article", websiteName: host, title: linkTitle, text: linkDesc, embedUrl: nil, embedType: nil, embedSize: nil, duration: nil, author: nil, isMediaLargeByDefault: false, imageIsVideoCover: false, image: linkThumb.map{TelegramMediaImage(imageId: MediaId(0x5743,rowid), …local file rep…)}, file: nil, story: nil, attributes: [], instantPage: nil)))` (`TC/SyncCore/SyncCore_TelegramMediaWebpage.swift:612`, content `:279`/~`:301`). Normalized = prepend `https://` if no scheme. |
| location | Not possible (walite stores only the place name, `ingest.go:101-103`). Keep text placeholder. |
| contact | `TelegramMediaContact(firstName: text, lastName: "", phoneNumber: "", peerId: nil, vCardData: nil)` (`SyncCore_TelegramMediaContact.swift:13`). |
| poll | Text placeholder (walite stores only the question). |

### Attributes
| WA field | Telegram |
|---|---|
| quoted_id | `store.message(chat:id:)`; if found `ReplyMessageAttribute(messageId: cloudId(quoted), threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil)` (`TC/SyncCore/SyncCore_ReplyMessageAttribute.swift:16`). |
| reactions `{emoji:[jid]}` | `ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: [MessageReaction(value: .builtin(emoji), count: n, chosenOrder: containsOwnJid ? 0 : nil)], recentPeers: [], topPeers: [])` (`SyncCore_ReactionsMessageAttribute.swift:403`, `:104`, `:13`); sort by count; own JID from `ready.jid`. |
| edited=1 | `EditedMessageAttribute(date: row.ts, isHidden: false)` (`SyncCore_EditedMessageAttribute.swift:9`). |
| forwarded=1 | `StoreMessageForwardInfo(authorId: nil, sourceId: nil, sourceMessageId: nil, date: ts, authorSignature: "WhatsApp", psaType: nil, flags: [])` (`PB/Message.swift:511`). |
| revoked=1 | `transaction.deleteMessages([cloudId], forEachMedia: nil)` (`PB/Postbox.swift:145`). |
| status | §4. |

Flags: fromMe → none; else `[.Incoming]`. Authors unchanged from M2. `msgUpdate` rebuilds text/entities/media/attributes with the same mapper (don't keep stale `current.media/attributes`).

## 2. On-demand media (WP2)

New `packages/TelegramMediaResources/Sources/TelegramMediaResources/WhatsAppMediaResource.swift`, modelled on `LocalFileGifMediaResource` (`MediaResources.swift:105`):
```
public final class WhatsAppMediaResource: TelegramMediaResource {
  public let chat: String; public let messageId: String; public let mimeType: String
  public init(chat: String, messageId: String, mimeType: String)
  id = MediaResourceId("wa-media:\(chat):\(messageId)"); size = nil
  init(decoder:) / encode(_:) keys "c","i","m"; isEqual compares chat+messageId
}
public final class WhatsAppLocalCopy: MediaResourceDataFetchCopyLocalItem { init(path: String); copyTo(url:) via FileManager.copyItem }
public enum WhatsAppMediaFetch { public static var fetch: ((WhatsAppMediaResource) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>)? }
```
Protocols: `PB/MediaResource.swift:11-17`, `TC/SyncCore/SyncCore_TelegramMediaResource.swift:4` (`MediaResourceDataCopyFile` in `TC/State/Fetch.swift:10` is private, hence `WhatsAppLocalCopy`).

Fetch seam: `packages/TelegramMediaUtils/Sources/TelegramMediaUtils/TelegramAccountAuxiliaryMethods.swift:7-17` — add `else if let resource = resource as? WhatsAppMediaResource { return WhatsAppMediaFetch.fetch?(resource) }` (runs before core fetch, `TC/Account/Account.swift:1771-1783`; nil = not mine).

Registration: `declareEncodable(WhatsAppMediaResource.self, f: { WhatsAppMediaResource(decoder: $0) })` in `Telegram-Mac/utils/DeclareEncodables.swift` next to `:11-15` (runs at `AppDelegate.swift:463`, before Postbox opens). INVARIANT: registered before any WA message is decoded.

Fetch (bridge, WP4, installed into `WhatsAppMediaFetch.fetch`): if msgs.media for (chat,id) exists on disk → `.copyLocalItem(WhatsAppLocalCopy(path))` (`PB/MediaBox.swift:81`) and complete; else send `{"c":"media","chat","id"}` and wait for `msgUpdate` (re-read media) or `mediaFailed {chat,id}` → fail `.generic`. Dedupe per key. Never `.moveLocalFile`.

## 3. Outgoing: composer → walite (WP1 core, WP4 bridge)

WP1 new `TC/SyncCore/WhatsAppCoreHooks.swift`:
```
public enum WhatsAppCoreHooks {
  public static var sendMessages: ((Postbox, [MessageId]) -> Void)?
  public static var react: ((MessageId, String) -> Void)?
  public static var edit: ((MessageId, String, [MessageTextEntity]) -> Signal<Bool, NoError>)?
  public static var markRead: ((PeerId) -> Void)?
}
```
Static is fine: the bridge is a process singleton (`claimActive`); the bridge ignores ids from other Postboxes.

WP1 core sites:
1. `TC/PendingMessages/EnqueueMessage.swift:731`, `:869`: remove both `isWhatsApp` early returns (normal pipeline: `.Unsent`, Local, reply attr, forwards, `addMessages`).
2. `TC/State/PendingMessageManager.swift:601-603`: replace `failMessages` with `if let h = WhatsAppCoreHooks.sendMessages { h(postbox, whatsAppIds) } else { failMessages(...) }`; keep the `:605` filter so the network path never sees WA ids.
3. `TC/State/SynchronizePeerReadState.swift:255`: `if peerId.isWhatsApp { WhatsAppCoreHooks.markRead?(peerId); return .single(readState) }`.
4. `TC/State/MessageReactions.swift:24` (`updateMessageReactionsInteractively`): if WA, first `.builtin(emoji)` or `""`, call `react` per id, `return .complete()` without `PendingReactionsMessageAttribute`.
5. `TC/PendingMessages/RequestEditMessage.swift:30`: if WA, `return (WhatsAppCoreHooks.edit?(messageId, text, entities?.entities ?? []) ?? .single(false)) |> castError(RequestEditMessageError.self) |> mapToSignal { $0 ? .single(.done(true)) : .fail(.generic) }`.
6. `TC/Account/Account.swift`: `public func injectWhatsAppInputActivity(chatPeerId: PeerId, peerId: PeerId, activity: PeerInputActivity, isPresent: Bool)` → `self.peerInputActivityManager.transaction { add/removeActivity(chatPeerId: PeerActivitySpace(peerId: chatPeerId, category: .global), …) }` (mirror `updateLocalInputActivity` `:1738`, incoming manager read at `:1720`; manager methods internal at `PeerInputActivityManager.swift:432`, `:438`).
7. `TC/State/AccountViewTracker.swift`: drop `isWhatsApp` ids in public `update…ForMessageIds` entry points.
8. `TC/SyncCore/SyncCore_Namespaces.swift`: add `WhatsAppThread = 6`; `isWhatsApp` covers 4,5,6; add `isWhatsAppThread`. (6 is the last free peer namespace; 7 = Empty.)
9. Regenerate `patches/submodules/telegram-ios.patch`.

WP4 new `WB/WhatsAppOutgoing.swift` — `sendMessages(postbox, ids)` on the bridge queue:
- namespace 6 → threads module (§6); one non-webpage media → `send` with `file` (mediaBox completed path, else the Local* resource's own path), `kind`, `mime`, `fileName`, `duration`, `width`, `height`, `thumb` (walite-protocol.md "send (media)"); stickers, albums in one message, unresolvable files → `.Failed`.
- text = `message.text` with entities converted back to WA markup; reply = `ReplyMessageAttribute` with Cloud id → rowid → msgs `id` (new store method) as `replyTo`.
- `{"c":"send","chat":jid,"text":…,"ref":"\(peerId.toInt64()):\(id.id)","replyTo":…}`; `inflight[ref] = MessageId`.
- `sent {ref,msg}`: rowid via store; `cloud = MessageId(peer, Cloud, rowid)`; one transaction: if `messageExists(id: cloud)` → delete pending; else `updateMessage(pending) { .update(StoreMessage(id: .Id(cloud), …globallyUniqueId: $0.globallyUniqueId, timestamp: Int32(msg.ts), flags: StoreMessageFlags($0.flags).subtracting([.Unsent, .Sending, .Failed]), …attributes/media kept…)) }`.
- `sendFailed {ref}` → `.Failed`.
- Importer skips `addMessages` when `messageExists(id:)`.
- Relaunch: on first `ready`, WA `Local` `.Unsent` messages not in inflight are matched to msgs (`from_me=1 AND text=? AND ts BETWEEN pendingTs-5 AND pendingTs+300`, rowid not already Cloud) → reconcile, else resend.
- Edit `{"c":"edit","chat","id","text"}` → true when msgUpdate for id arrives within 10 s. React `{"c":"react","chat","id","text"}`. markRead `{"c":"read","chat"}`.
- Unverified: interactive read reaching `pushPeerReadState` for indexBased; fallback: call bridge markRead in `AccountContext.applyMaxReadIndex` (`Telegram-Mac/account/AccountContext.swift:1238`).

## 4. Checkmarks
UI: `ChatHistoryEntry.swift:1287-1295` sets `isRead` from outgoing read index; `ChatRightView.swift:383-384`; single vs double check. Mapping: pending `.Unsent`; sent/delivered single; read/played double; sendFailed `.Failed`.
WP4: `applyReadStates` switches to `Cloud`, sets `maxOutgoingReadIndex` = index of newest `from_me=1 AND status IN ('read','played')` row (new store method); on msgUpdate with read/played, `transaction.applyOutgoingReadMaxIndex(message.index)` (`PB/Postbox.swift:248`).

## 5. Avatars, typing, Telegram-only UI
Avatars (WP4): after `chats`, send `{"c":"avatar","chat":jid}` for JIDs with missing/older-than-24h avatar (bridge.sqlite `avatars(jid PRIMARY KEY, path, mtime, checked INT)`). On `avatar {chat,path}`: empty → photo []; else `res = LocalFileReferenceMediaResource(localFilePath: path, randomId: hash(jid,mtime), isUniquelyReferencedTemporaryFile: false, size: nil)`, `postbox.mediaBox.storeResourceData(res.id, data: Data(contentsOf: path))` (`PB/MediaBox.swift:314`) BEFORE upserting the peer with photo `[TelegramMediaImageRepresentation(dimensions:resource:res,progressiveSizes:[],immediateThumbnailData:nil)]` (`SyncCore_TelegramUser.swift:260`, `SyncCore_TelegramGroup.swift:172`). `upsertPeers` must keep existing photo.
Typing (WP4): on `ready`, `{"c":"presence","chat":jid}` for ≤50 chats active in 7 days; on `typing {chat,sender,state}` → `account.injectWhatsAppInputActivity(chatPeerId:, peerId: group ? senderPeer : chatPeer, activity: .typingText, isPresent: state == "composing")`. Bridge needs `Account` (constructor change at `AccountContext.swift:553`).
UI (WP5):
- `packages/TelegramUtils/Sources/TelegramUtils/PeerStatusText.swift:80`: WA → "WhatsApp" (phone if known); threads "<status>".
- Call buttons `packages/ChatUI/Sources/ChatUI/ChatTitleBarView.swift:567-569`, `ChatHeaderBubblesView.swift:840`: `&& !peer.id.isWhatsApp`.
- `packages/PeerInfoUI/Sources/PeerInfoUI/UserInfoEntries.swift:576-583`: hide call/video/gift/block/share-contact rows for WA.
- PRIVACY: `packages/ChatUI/Sources/ChatUI/ChatInterfaceStateContextQueries.swift:665`, `:673` send typed URLs to Telegram (`webpagePreview`) — skip for WA.
- `MessagePermissions.swift:150` canDeleteForEveryone → false for WA; `:405` canPin → false.

## 6. Threads + notes
1. Thread = `TelegramGroup` in peer namespace 6: `TelegramGroup(id:, title:, photo: [], participantCount: 0, role: .creator(rank: nil), membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: created, version: 0)`; PeerId.Id = `threads.id + (1<<20)` from TG-WA `notes.db` (`~/Library/Application Support/TG-WA/whatsapp/notes.db`, DDL in walite-protocol.md).
2. "Add to thread" = Telegram's own Forward into the thread chat: pending Local copy with forward info → `sendMessages` → `WhatsAppThreads.handleOutgoing`: forward copy → `thread_items` row; plain text → `notes(thread_id,'me',body,ts)`; map to a Cloud id via bridge.sqlite `thread_msgs(id INTEGER PRIMARY KEY AUTOINCREMENT, thread_id, kind TEXT, chat TEXT, msg_id TEXT, note_id INT, UNIQUE(thread_id,kind,chat,msg_id,note_id))`; rewrite pending→Cloud as §3.
3. Context-menu shortcut: `public var threadMessageMenuItems: ((Message) -> [ContextMenuItem])?` in `ChatUIHooks` (`packages/ChatUI/Sources/ChatUI/ChatUIHooks.swift:51`); appended in `chatMenuItems` (`ChatMessageMenuItems.swift:385`) for namespace 4/5 messages; installed in `Telegram-Mac/packages-integration/hooks/ChatUIHooksInstall.swift:175`: "Add to thread ▸" (open/waiting threads) + "New thread…".
4. Import: items = mapper output of the original (media shared), timestamp = added_at, `forwardInfo = StoreMessageForwardInfo(authorId: origAuthor, sourceId: origChatPeer, sourceMessageId: cloudId(orig), date: orig.ts, authorSignature: nil, psaType: nil, flags: [])`; notes: author "me" outgoing, "claude" incoming from a synthetic TelegramUser "Claude" (namespace 6, id 1). Original edited/revoked → update/delete copies.
5. Status: `/open`, `/waiting`, `/done` typed in a thread sets status (no note stored); shown in status line; `done` → archive group (`Namespaces.PeerGroup.archive`).
6. Folder: second synthetic filter `threadsFolderId = 0x5754` "Threads" in `WhatsAppLayer.swift`; `ChatListFilterPredicate.swift:169-171`: WhatsApp folder = `isWhatsApp && !isWhatsAppThread`, Threads = namespace 6; add in `ChatListFilterPreferences.swift:118-119`.
7. Note: TG-WA's notes.db differs from WALite's; walite-mcp would need `WALITE_DIR` pointed at TG-WA to see these threads.

## 7. Work packages
- WP1 TelegramCore seams (Opus): §3 items 1-9. Files: `TC/SyncCore/WhatsAppCoreHooks.swift` (new), `SyncCore_Namespaces.swift`, `EnqueueMessage.swift`, `PendingMessageManager.swift`, `SynchronizePeerReadState.swift`, `MessageReactions.swift`, `RequestEditMessage.swift`, `Account.swift`, `AccountViewTracker.swift`, the patch.
- WP2 media resource + fetch seam (Haiku): §2. Files: `WhatsAppMediaResource.swift` (new), `TelegramAccountAuxiliaryMethods.swift`, `DeclareEncodables.swift`.
- WP3 content mapper + store (Haiku): §1. Files: `WB/WhatsAppStore.swift` (columns, `rowIdToId`, `latestReadOutgoingRowId`, avatars/thread_msgs tables), `WB/WhatsAppContentMapper.swift` (new, pure: `map(row:chatPeer:resolve:mentionPeer:ownJid:) -> (text, attributes, media, tags, forwardInfo)`).
- WP4 bridge wiring (Opus): §0 migration (meta `schema` < 3 → delete WA Local ids, lastRowId = 0, schema = 3, full import), §1 wiring, §3 bridge, §4, §5 avatars/typing. Files: `WB/WhatsAppBridge.swift`, `WB/WhatsAppOutgoing.swift` (new), `WB/WhatsAppSidecar.swift`, `Telegram-Mac/account/AccountContext.swift`. Exposes `WhatsAppThreadSink` for WP6.
- WP5 UI neutralization (Haiku): §5 UI. Files listed there.
- WP6 threads (Opus + Haiku menu): §6.
Order: WP1, WP2, WP3, WP5 in parallel → WP4 → WP6.

## 8. Needs walite changes
Location coordinates, contact vCard, poll options, sending media, outgoing typing, revoke, ref on edit errors.

## 9. Unverified
Cloud-namespace network surface beyond WP1 item 7; interactive read → pushPeerReadState for indexBased; reactions offered without cachedData; nil-author forward rendering; PendingMessageManager re-fire on resend; namespace-6 special cases; APFS clone; animated stickers; typing timeout; `ReactionsMessageAttribute.RecentPeer` init; exact `chatMenuItems` insertion line; `UserInfoEntries` call rows; attach button not hidden (media sends end `.Failed`).
