-- Separate cache.db. External references use stable UUID or input digest only.
PRAGMA journal_mode=WAL;
BEGIN;
CREATE TABLE responses (
 cache_key BLOB PRIMARY KEY CHECK(length(cache_key)=32), provider TEXT NOT NULL,
 fetched_ms INTEGER NOT NULL, expires_ms INTEGER NOT NULL, codec TEXT NOT NULL, payload BLOB NOT NULL
) STRICT, WITHOUT ROWID;
CREATE INDEX expiry ON responses(expires_ms);
CREATE TABLE fingerprints (
 pcm_hash BLOB NOT NULL CHECK(length(pcm_hash)=32), engine TEXT NOT NULL, fingerprint BLOB NOT NULL,
 PRIMARY KEY(pcm_hash,engine)
) STRICT;
CREATE TABLE search_docs (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16), revision INTEGER NOT NULL,
 normalized TEXT NOT NULL
) STRICT;
-- Rebuild with INSERT INTO search_fts(search_fts) VALUES('rebuild') after loading search_docs.
CREATE VIRTUAL TABLE search_fts USING fts5(normalized, content='search_docs', content_rowid='id',
 tokenize='trigram', detail=none);
PRAGMA user_version=1;
COMMIT;
