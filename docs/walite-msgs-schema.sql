CREATE TABLE msgs(id TEXT, chat TEXT, sender TEXT, name TEXT, from_me INT, text TEXT, ts INT, kind TEXT, raw BLOB, thumb TEXT, media TEXT, mime TEXT, file_name TEXT, duration INT, transcript TEXT, ocr TEXT, quoted_id TEXT, quoted_sender TEXT, quoted_text TEXT, reactions TEXT, edited INT DEFAULT 0, revoked INT DEFAULT 0, forwarded INT DEFAULT 0, status TEXT, link_url TEXT, link_title TEXT, link_desc TEXT, link_thumb TEXT, mentions TEXT, width INT, height INT, PRIMARY KEY(chat,id));
CREATE INDEX msgs_chat_ts ON msgs(chat, ts);
CREATE TABLE chats(jid TEXT PRIMARY KEY, name TEXT, last TEXT, ts INT, unread INT DEFAULT 0);
CREATE VIRTUAL TABLE msgs_fts USING fts5(text, transcript, ocr, content='msgs', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2')
/* msgs_fts(text,transcript,ocr) */;
CREATE TABLE 'msgs_fts_data'(id INTEGER PRIMARY KEY, block BLOB);
CREATE TABLE 'msgs_fts_idx'(segid, term, pgno, PRIMARY KEY(segid, term)) WITHOUT ROWID;
CREATE TABLE 'msgs_fts_docsize'(id INTEGER PRIMARY KEY, sz BLOB);
CREATE TABLE 'msgs_fts_config'(k PRIMARY KEY, v) WITHOUT ROWID;
CREATE TRIGGER msgs_ai AFTER INSERT ON msgs BEGIN
  INSERT INTO msgs_fts(rowid,text,transcript,ocr) VALUES(new.rowid,new.text,new.transcript,new.ocr); END;
CREATE TRIGGER msgs_ad AFTER DELETE ON msgs BEGIN
  INSERT INTO msgs_fts(msgs_fts,rowid,text,transcript,ocr) VALUES('delete',old.rowid,old.text,old.transcript,old.ocr); END;
CREATE TRIGGER msgs_au AFTER UPDATE OF text,transcript,ocr ON msgs BEGIN
  INSERT INTO msgs_fts(msgs_fts,rowid,text,transcript,ocr) VALUES('delete',old.rowid,old.text,old.transcript,old.ocr);
  INSERT INTO msgs_fts(rowid,text,transcript,ocr) VALUES(new.rowid,new.text,new.transcript,new.ocr); END;
