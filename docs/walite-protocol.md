# WALite contracts

## Files
| File | Owner (writer) | Readers |
|---|---|---|
| `session.db` (0600) | walite-core only | none |
| `msgs.db` | walite-core only | walite-mcp (read-only) |
| `notes.db` | WALite.app + walite-mcp | both |
| `media/<msgid>.<ext>`, `thumbs/<msgid>.jpg` | walite-core | app, mcp |

Data dir: `$WALITE_DIR` or `~/Library/Application Support/WALite/`.

Accepted side effect: walite-mcp's read-only connection may create `msgs.db-wal` and `msgs.db-shm` if they are absent. These are the same WAL files walite-core uses; `msgs.db` itself is never written.

## walite-core stdio (JSON lines)
Commands go to stdin as `{"c": ..., ...}`. Fields: `chat`, `id`, `text`, `ref`, `q`, `before`, `limit`.

| c | args | result events |
|---|---|---|
| chats | – | chats |
| history | chat, before? (unix s), beforeId? (keyset tiebreak), limit? | history |
| msgs | ref, items: [{chat,id}] | msgs {ref, msgs} |
| send | chat, text, ref | sent / sendFailed |
| read | chat | – |
| logout | – | loggedOut |
| media | chat, id | msgUpdate (with `media` path) / mediaFailed |
| search | q, chat?, limit? | search |
| setOcr | chat, id, text | msgUpdate |
| transcribe | chat, id | msgUpdate (with `transcript`) / transcribeFailed |

Events go to stdout as `{"t": ..., ...}`.

| t | fields |
|---|---|
| qr | code |
| connecting / ready / loggedOut | – |
| chats | chats: [Chat] |
| history | chat, msgs: [Msg] oldest→newest, older: bool, complete: bool (local store exhausted) |
| historyMore | chat (new history arrived from the phone) |
| msg | msg (live message) |
| msgUpdate | msg (full row; replace in place) |
| sent / sendFailed | ref, msg |
| mediaFailed / transcribeFailed | chat, id, msg (error string) |
| search | q, results: [Msg] newest first |
| error | msg (string) |

`Msg`: `id, chat, sender, name?, fromMe, text, ts, kind?, thumb?, media?, mime?, fileName?, duration?, transcript?, ocr?`
`kind`: "" (text) | image | video | voice | audio | document | sticker | location | contact | poll.
`text` is the body or caption. Paths are absolute.

## msgs.db (walite-core)
```sql
msgs(id, chat, sender, name, from_me INT, text, ts INT, kind, raw BLOB, thumb, media, mime,
     file_name, duration INT, transcript, ocr, PRIMARY KEY(chat,id))
chats(jid PRIMARY KEY, name, last, ts INT, unread INT)
msgs_fts USING fts5(text, transcript, ocr, content='msgs')   -- kept in sync by triggers
```
`raw` = serialized `waE2E.Message` for media kinds (input to `cli.DownloadAny`).

## notes.db (shared by app + mcp; both run this DDL with IF NOT EXISTS)
```sql
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS threads(
  id INTEGER PRIMARY KEY, title TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'open', -- open|waiting|done
  created INT NOT NULL, updated INT NOT NULL, created_by TEXT NOT NULL DEFAULT 'me');  -- me|claude
CREATE TABLE IF NOT EXISTS thread_items(
  thread_id INT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
  chat TEXT NOT NULL, msg_id TEXT NOT NULL, added_by TEXT NOT NULL DEFAULT 'me', added_at INT NOT NULL,
  PRIMARY KEY(thread_id, chat, msg_id));
CREATE TABLE IF NOT EXISTS notes(
  id INTEGER PRIMARY KEY, thread_id INT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
  author TEXT NOT NULL,  -- me|claude
  body TEXT NOT NULL, ts INT NOT NULL);
CREATE INDEX IF NOT EXISTS notes_thread ON notes(thread_id, ts);
```
Timestamps are unix seconds.

## v0.3 additions
Commands:
| c | args | result |
|---|---|---|
| send | + `replyTo` (msg id in same chat, optional) | sent (msg carries quoted*) |
| send (media) | + `file` (abs path, read only), `kind` (image\|video\|voice\|audio\|document), `mime`, `fileName?`, `duration?`, `width?`, `height?`, `thumb?` (abs JPEG path); `text` is the caption (must be "" for voice/audio) | sent (msg carries kind, media = core's own copy, thumb) / sendFailed |
| react | chat, id, text (emoji; "" removes) | msgUpdate on the target |
| avatar | chat (any user/group JID) | avatar {chat, path} (path "" = none) |
| presence | chat | subscribes; then typing events |

Events: `avatar {chat, path}`, `typing {chat, sender, state: composing|paused}`; `ready` also carries `jid` (own JID).

New `Msg` fields (all optional): `quotedId, quotedSender, quotedText, reactions {emoji: [senderJID]}, edited, revoked, forwarded, status (sent|delivered|read|played, fromMe only), linkURL, linkTitle, linkDesc, linkThumb (abs path), mentions {number: name}`.
Edits and revokes update the ORIGINAL row (text replaced + edited=1, or revoked=1 + text cleared) and emit msgUpdate; they never create rows. Reactions and receipts likewise emit msgUpdate for the target.

msgs.db columns added: quoted_id, quoted_sender, quoted_text, reactions (JSON), edited INT, revoked INT, forwarded INT, status, link_url, link_title, link_desc, link_thumb, mentions (JSON).
Avatars: `<dataDir>/avatars/<safe jid>.jpg`.

## v0.4 additions
| c | args | result |
|---|---|---|
| edit | chat, id, text (own message, ≤ 15 min) | msgUpdate (text replaced, edited=1) / error |
