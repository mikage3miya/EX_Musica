-- EX_Musica physical design draft 2. Run once on an EMPTY musica.db.
-- Enable foreign keys on every connection. All timestamps are UTC epoch ms.
PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
BEGIN;
-- Public identity for all referenceable catalog and workflow objects.
CREATE TABLE objects (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 kind TEXT NOT NULL CHECK(kind IN ('library','release_group','release','copy','song',
 'recording','track','file','entity','work','franchise','link','credit','usage',
 'art','playlist','batch','plan','job','rule','candidate','backup','ban')),
 revision INTEGER NOT NULL DEFAULT 1 CHECK(revision>0), created_ms INTEGER NOT NULL, retired_ms INTEGER
) STRICT;
CREATE TRIGGER fixed_identity BEFORE UPDATE OF uuid,kind,id ON objects
BEGIN SELECT RAISE(ABORT,'immutable object identity'); END;

CREATE TABLE libraries (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL, root TEXT UNIQUE, last_scan_ms INTEGER
) STRICT;
CREATE TABLE release_groups (
 id INTEGER PRIMARY KEY REFERENCES objects, title TEXT NOT NULL, original_date TEXT
) STRICT;
CREATE TABLE releases (
 id INTEGER PRIMARY KEY REFERENCES objects, group_id INTEGER REFERENCES release_groups,
 title TEXT NOT NULL, album_artist TEXT, release_date TEXT, edition TEXT, media TEXT,
 catalog_no TEXT, barcode TEXT, label TEXT, country TEXT, release_type TEXT,
 event_name TEXT, expected_discs INTEGER CHECK(expected_discs>0),
 CHECK(release_date IS NULL OR release_date GLOB '[0-9][0-9][0-9][0-9]' OR
 release_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' OR
 release_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]')
) STRICT;
CREATE INDEX releases_group ON releases(group_id);
CREATE INDEX releases_catalog ON releases(catalog_no) WHERE catalog_no IS NOT NULL;
CREATE TABLE media (
 release_id INTEGER NOT NULL REFERENCES releases, disc_no INTEGER NOT NULL CHECK(disc_no>0),
 subtitle TEXT, catalog_no TEXT, expected_tracks INTEGER CHECK(expected_tracks>=0),
 PRIMARY KEY(release_id,disc_no)
) STRICT, WITHOUT ROWID;
CREATE TABLE songs (
 id INTEGER PRIMARY KEY REFERENCES objects, title TEXT NOT NULL, original_date TEXT
) STRICT;
CREATE TABLE recordings (
 id INTEGER PRIMARY KEY REFERENCES objects, song_id INTEGER REFERENCES songs,
 mix TEXT, duration_ms INTEGER CHECK(duration_ms>0), isrc TEXT,
 vocal_state TEXT NOT NULL DEFAULT 'unknown' CHECK(vocal_state IN ('unknown','vocals','instrumental','spoken'))
) STRICT;
CREATE INDEX recordings_song ON recordings(song_id);
CREATE TABLE tracks (
 id INTEGER PRIMARY KEY REFERENCES objects, release_id INTEGER NOT NULL, disc_no INTEGER NOT NULL,
 track_no INTEGER NOT NULL CHECK(track_no>=0), recording_id INTEGER REFERENCES recordings,
 title TEXT NOT NULL, artist_credit TEXT, duration_ms INTEGER CHECK(duration_ms>0),
 FOREIGN KEY(release_id,disc_no) REFERENCES media, UNIQUE(release_id,disc_no,track_no),
 UNIQUE(id,release_id)
) STRICT;
CREATE INDEX tracks_recording ON tracks(recording_id);
CREATE TABLE copies (
 id INTEGER PRIMARY KEY REFERENCES objects, library_id INTEGER NOT NULL REFERENCES libraries,
 release_id INTEGER NOT NULL REFERENCES releases, rel_dir TEXT NOT NULL, path_key TEXT NOT NULL,
 source TEXT, spec TEXT, split_policy TEXT NOT NULL DEFAULT 'default'
 CHECK(split_policy IN ('default','retain','image','skip')),
 sidecar_revision INTEGER NOT NULL DEFAULT 0, incomplete_accepted INTEGER NOT NULL DEFAULT 0
 CHECK(incomplete_accepted IN (0,1)), UNIQUE(library_id,path_key), UNIQUE(id,release_id)
) STRICT;
CREATE INDEX copies_release ON copies(release_id,spec);
-- All paths below are relative to the copy directory. Files survive loss of the medium.
CREATE TABLE files (
 id INTEGER PRIMARY KEY REFERENCES objects, copy_id INTEGER NOT NULL REFERENCES copies,
 rel_path TEXT NOT NULL, path_key TEXT NOT NULL,
 kind TEXT NOT NULL CHECK(kind IN ('audio','cue','lrc','cover','attachment','sidecar')),
 bytes INTEGER NOT NULL CHECK(bytes>=0), mtime_ms INTEGER, sha256 BLOB CHECK(length(sha256)=32),
 state TEXT NOT NULL DEFAULT 'present' CHECK(state IN ('present','missing','changed','damaged','unreadable')),
 verified_ms INTEGER, UNIQUE(copy_id,path_key), UNIQUE(id,copy_id)
) STRICT;
CREATE UNIQUE INDEX one_front ON files(copy_id) WHERE kind='cover';
CREATE INDEX file_hash ON files(sha256) WHERE sha256 IS NOT NULL;
CREATE TABLE audio (
 file_id INTEGER PRIMARY KEY REFERENCES files, codec TEXT NOT NULL, sample_rate INTEGER NOT NULL CHECK(sample_rate>0),
 bits INTEGER CHECK(bits>0), channels INTEGER NOT NULL CHECK(channels>0), layout TEXT,
 sample_count INTEGER NOT NULL CHECK(sample_count>0), bitrate INTEGER, rate_mode TEXT,
 pcm_hash BLOB CHECK(length(pcm_hash)=32), hash_profile TEXT, original_codec TEXT, compression INTEGER,
 CHECK(pcm_hash IS NULL OR hash_profile IS NOT NULL)
) STRICT;
CREATE INDEX audio_pcm ON audio(pcm_hash) WHERE pcm_hash IS NOT NULL;
-- A playable instance in a particular copy. Half-open sample boundaries per channel.
CREATE TABLE copy_tracks (
 copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL, release_id INTEGER NOT NULL,
 file_id INTEGER NOT NULL REFERENCES audio(file_id), start_sample INTEGER NOT NULL DEFAULT 0,
 end_sample INTEGER NOT NULL, cue_file_id INTEGER, subsong INTEGER, segment_hash BLOB CHECK(length(segment_hash)=32),
 PRIMARY KEY(copy_id,track_id), UNIQUE(file_id,start_sample),
 FOREIGN KEY(copy_id,release_id) REFERENCES copies(id,release_id),
 FOREIGN KEY(track_id,release_id) REFERENCES tracks(id,release_id),
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id),
 FOREIGN KEY(cue_file_id,copy_id) REFERENCES files(id,copy_id),
 CHECK(start_sample>=0 AND end_sample>start_sample)
) STRICT, WITHOUT ROWID;
CREATE INDEX instances_track ON copy_tracks(track_id);
CREATE TABLE tag_snapshots (
 file_id INTEGER NOT NULL REFERENCES files, revision INTEGER NOT NULL,
 tags_json TEXT NOT NULL CHECK(json_valid(tags_json)), captured_ms INTEGER NOT NULL,
 PRIMARY KEY(file_id,revision)
) STRICT, WITHOUT ROWID;
CREATE TABLE external_ids (
 target INTEGER NOT NULL REFERENCES objects, namespace TEXT NOT NULL, value TEXT NOT NULL,
 PRIMARY KEY(target,namespace,value)
) STRICT, WITHOUT ROWID;
CREATE INDEX resolve_external ON external_ids(namespace,value);
CREATE TABLE attributes (
 target INTEGER NOT NULL REFERENCES objects, field TEXT NOT NULL CHECK(field IN ('genre','language','version','song_type','copyright')),
 ordinal INTEGER NOT NULL CHECK(ordinal>=0), value TEXT NOT NULL,
 PRIMARY KEY(target,field,ordinal), UNIQUE(target,field,value)
) STRICT, WITHOUT ROWID;
CREATE INDEX attribute_filter ON attributes(field,value);

-- People, groups, roles, projects and works. Names need not be unique.
CREATE TABLE entities (
 id INTEGER PRIMARY KEY REFERENCES objects, kind TEXT NOT NULL CHECK(kind IN ('person','character','group','circle')),
 name TEXT NOT NULL, disambiguation TEXT
) STRICT;
CREATE INDEX entity_name ON entities(name);
CREATE TABLE identities (
 entity_id INTEGER NOT NULL REFERENCES entities, official_name TEXT NOT NULL, note TEXT,
 PRIMARY KEY(entity_id,official_name)
) STRICT, WITHOUT ROWID;
CREATE TABLE franchises (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL, kind TEXT NOT NULL
) STRICT;
CREATE TABLE works (
 id INTEGER PRIMARY KEY REFERENCES objects, title TEXT NOT NULL, kind TEXT NOT NULL, premiere TEXT
) STRICT;
-- Each semantic edge has a stable ID for evidence, review and revision.
CREATE TABLE links (
 id INTEGER PRIMARY KEY REFERENCES objects, src INTEGER NOT NULL REFERENCES objects, dst INTEGER NOT NULL REFERENCES objects,
 kind TEXT NOT NULL CHECK(kind IN ('contains','subunit','member','voice','singing_voice','performance',
 'exclusive','affiliation','work_project','song_project','recording_project','adaptation','sequel',
 'collaboration','arranged_from','original_work')),
 scope_work INTEGER REFERENCES works, role TEXT, language TEXT, valid_from TEXT, valid_to TEXT,
 status TEXT NOT NULL CHECK(status IN ('pending','confirmed','rejected')),
 CHECK(src<>dst), CHECK(valid_to IS NULL OR valid_from IS NULL OR valid_from<=valid_to)
) STRICT;
CREATE UNIQUE INDEX link_key ON links(kind,src,dst,ifnull(scope_work,0),ifnull(role,''),ifnull(language,''),ifnull(valid_from,''));
CREATE INDEX link_walk ON links(src,kind,status,dst);
CREATE INDEX link_reverse ON links(dst,kind,status,src);
CREATE TABLE credits (
 id INTEGER PRIMARY KEY REFERENCES objects, target INTEGER NOT NULL REFERENCES objects,
 entity_id INTEGER NOT NULL REFERENCES entities, role TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
 credited_as TEXT NOT NULL, character_id INTEGER REFERENCES entities,
 status TEXT NOT NULL CHECK(status IN ('pending','confirmed','rejected')),
 UNIQUE(target,role,ordinal)
) STRICT;
CREATE INDEX credits_by_artist ON credits(entity_id,role,status,target);
CREATE TABLE work_usages (
 id INTEGER PRIMARY KEY REFERENCES objects, recording_id INTEGER NOT NULL REFERENCES recordings,
 work_id INTEGER NOT NULL REFERENCES works, usage TEXT NOT NULL, number INTEGER CHECK(number>0),
 episodes TEXT, status TEXT NOT NULL CHECK(status IN ('pending','confirmed','rejected'))
) STRICT;
CREATE UNIQUE INDEX usage_key ON work_usages(work_id,usage,ifnull(number,0),recording_id,ifnull(episodes,''));
CREATE INDEX usage_recording ON work_usages(recording_id);

-- Evidence, versioned human decisions, locks and reusable rejection records.
CREATE TABLE sources (
 id INTEGER PRIMARY KEY, provider TEXT NOT NULL, item_key TEXT NOT NULL, url TEXT, fetched_ms INTEGER NOT NULL,
 UNIQUE(provider,item_key)
) STRICT;
CREATE TABLE candidates (
 id INTEGER PRIMARY KEY REFERENCES objects, target INTEGER NOT NULL REFERENCES objects,
 domain TEXT NOT NULL, source_id INTEGER REFERENCES sources, payload TEXT NOT NULL CHECK(json_valid(payload)),
 rationale TEXT, score REAL CHECK(score BETWEEN 0 AND 1),
 state TEXT NOT NULL CHECK(state IN ('new','review','accepted','rejected','stale'))
) STRICT;
CREATE INDEX candidate_lookup ON candidates(target,domain,state);
CREATE TABLE field_state (
 target INTEGER NOT NULL REFERENCES objects, field TEXT NOT NULL, source_id INTEGER REFERENCES sources,
 candidate_id INTEGER REFERENCES candidates, status TEXT NOT NULL CHECK(status IN ('pending','auto','human','conflict')),
 locked INTEGER NOT NULL DEFAULT 0 CHECK(locked IN (0,1)), changed_ms INTEGER NOT NULL,
 PRIMARY KEY(target,field)
) STRICT, WITHOUT ROWID;
CREATE TABLE decisions (
 seq INTEGER PRIMARY KEY AUTOINCREMENT, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 target INTEGER NOT NULL REFERENCES objects, action TEXT NOT NULL, field TEXT,
 change_json TEXT NOT NULL CHECK(json_valid(change_json)), actor TEXT NOT NULL, created_ms INTEGER NOT NULL,
 reverses INTEGER REFERENCES decisions(seq)
) STRICT;
CREATE INDEX decision_history ON decisions(target,seq);
CREATE TRIGGER decisions_keep BEFORE DELETE ON decisions BEGIN SELECT RAISE(ABORT,'append-only'); END;
CREATE TRIGGER decisions_immutable BEFORE UPDATE ON decisions BEGIN SELECT RAISE(ABORT,'append-only'); END;
CREATE TABLE bans (
 id INTEGER PRIMARY KEY REFERENCES objects, target INTEGER NOT NULL REFERENCES objects,
 domain TEXT NOT NULL, provider TEXT NOT NULL, item_key TEXT, content_hash BLOB CHECK(length(content_hash)=32),
 reason TEXT NOT NULL, decision_seq INTEGER NOT NULL REFERENCES decisions, revoked_seq INTEGER REFERENCES decisions,
 CHECK(item_key IS NOT NULL OR content_hash IS NOT NULL), CHECK(revoked_seq IS NULL OR revoked_seq>decision_seq)
) STRICT;
CREATE UNIQUE INDEX ban_item ON bans(target,domain,provider,item_key) WHERE revoked_seq IS NULL AND item_key IS NOT NULL;
CREATE INDEX ban_content ON bans(target,domain,provider,content_hash) WHERE revoked_seq IS NULL AND content_hash IS NOT NULL;

-- Final external .lrc only. Drafts and time codes never belong in the core database.
CREATE TABLE track_lrc (
 copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL, lrc_file_id INTEGER NOT NULL UNIQUE,
 source_id INTEGER REFERENCES sources,
 origin TEXT NOT NULL CHECK(origin IN ('local','web','manual','asr','ocr')),
 text_state TEXT NOT NULL CHECK(text_state IN ('auto','human')),
 timing_state TEXT NOT NULL CHECK(timing_state IN ('auto','human')),
 locked INTEGER NOT NULL DEFAULT 0 CHECK(locked IN (0,1)),
 PRIMARY KEY(copy_id,track_id), FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 FOREIGN KEY(lrc_file_id,copy_id) REFERENCES files(id,copy_id),
 CHECK(origin NOT IN ('asr','ocr') OR text_state='human')
) STRICT, WITHOUT ROWID;
CREATE INDEX lrc_by_track ON track_lrc(track_id);
CREATE TABLE artworks (
 id INTEGER PRIMARY KEY REFERENCES objects, copy_id INTEGER NOT NULL REFERENCES copies, source_id INTEGER REFERENCES sources,
 file_id INTEGER, sha256 BLOB NOT NULL CHECK(length(sha256)=32), phash BLOB, width INTEGER CHECK(width>0),
 height INTEGER CHECK(height>0), status TEXT NOT NULL CHECK(status IN ('candidate','approved','rejected','previous')),
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id), CHECK(status<>'approved' OR file_id IS NOT NULL)
) STRICT;
CREATE UNIQUE INDEX approved_art ON artworks(copy_id) WHERE status='approved';
CREATE TABLE playlists (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('static','smart')),
 prompt TEXT, query_version INTEGER, query_json TEXT CHECK(json_valid(query_json)),
 CHECK(kind='static' OR (query_version IS NOT NULL AND query_json IS NOT NULL))
) STRICT;
CREATE TABLE playlist_items (
 playlist_id INTEGER NOT NULL REFERENCES playlists, list_kind TEXT NOT NULL CHECK(list_kind IN ('fixed','include','exclude','last_result')),
 position INTEGER NOT NULL CHECK(position>=0), copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL,
 PRIMARY KEY(playlist_id,list_kind,position), FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks
) STRICT, WITHOUT ROWID;

-- Import, durable operations and scheduling.
CREATE TABLE inboxes (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16), root TEXT NOT NULL UNIQUE,
 watch INTEGER NOT NULL CHECK(watch IN (0,1)), stable_seconds INTEGER NOT NULL DEFAULT 120 CHECK(stable_seconds>=0)
) STRICT;
CREATE TABLE rules (
 id INTEGER PRIMARY KEY REFERENCES objects, inbox_id INTEGER REFERENCES inboxes, priority INTEGER NOT NULL,
 enabled INTEGER NOT NULL CHECK(enabled IN (0,1)), rule_json TEXT NOT NULL CHECK(json_valid(rule_json))
) STRICT;
CREATE TABLE settings (
 name TEXT PRIMARY KEY, value_json TEXT NOT NULL CHECK(json_valid(value_json))
) STRICT, WITHOUT ROWID;
CREATE TABLE batches (
 id INTEGER PRIMARY KEY REFERENCES objects, mode TEXT NOT NULL CHECK(mode IN ('dry_run','conservative','standard','verify','restore')),
 state TEXT NOT NULL, created_ms INTEGER NOT NULL, completed_ms INTEGER
) STRICT;
CREATE TABLE inputs (
 id INTEGER PRIMARY KEY, batch_id INTEGER NOT NULL REFERENCES batches, inbox_id INTEGER NOT NULL REFERENCES inboxes,
 path_key TEXT NOT NULL, rel_path TEXT NOT NULL, bytes INTEGER NOT NULL CHECK(bytes>=0), mtime_ms INTEGER NOT NULL,
 sha256 BLOB CHECK(length(sha256)=32), archive_parent INTEGER REFERENCES inputs, state TEXT NOT NULL,
 UNIQUE(batch_id,inbox_id,path_key)
) STRICT;
CREATE TABLE plans (
 id INTEGER PRIMARY KEY REFERENCES objects, batch_id INTEGER NOT NULL REFERENCES batches, copy_id INTEGER REFERENCES copies,
 target_library INTEGER NOT NULL REFERENCES libraries, target_dir TEXT NOT NULL, snapshot_hash BLOB NOT NULL CHECK(length(snapshot_hash)=32),
 risk TEXT NOT NULL CHECK(risk IN ('green','yellow','orange','red')), state TEXT NOT NULL,
 approval_seq INTEGER REFERENCES decisions, summary_json TEXT NOT NULL CHECK(json_valid(summary_json)),
 CHECK(state NOT IN ('approved','executing','committed') OR
 (risk<>'red' AND (risk='green' OR approval_seq IS NOT NULL)))
) STRICT;
CREATE INDEX plan_queue ON plans(batch_id,state,risk);
CREATE TABLE rule_hits (
 plan_id INTEGER NOT NULL REFERENCES plans, rule_id INTEGER NOT NULL REFERENCES rules,
 rule_revision INTEGER NOT NULL, evidence TEXT NOT NULL CHECK(json_valid(evidence)),
 PRIMARY KEY(plan_id,rule_id)
) STRICT, WITHOUT ROWID;
CREATE TABLE plan_inputs (
 plan_id INTEGER NOT NULL REFERENCES plans, input_id INTEGER NOT NULL REFERENCES inputs,
 PRIMARY KEY(plan_id,input_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX shared_input ON plan_inputs(input_id);
CREATE TABLE operations (
 id INTEGER PRIMARY KEY, plan_id INTEGER NOT NULL REFERENCES plans, step INTEGER NOT NULL, input_id INTEGER REFERENCES inputs,
 action TEXT NOT NULL, destination TEXT, state TEXT NOT NULL, result_hash BLOB CHECK(length(result_hash)=32),
 recovery_json TEXT NOT NULL CHECK(json_valid(recovery_json)), UNIQUE(plan_id,step)
) STRICT;
CREATE TABLE jobs (
 id INTEGER PRIMARY KEY REFERENCES objects, batch_id INTEGER REFERENCES batches, target INTEGER REFERENCES objects,
 queue TEXT NOT NULL CHECK(queue IN ('io','strata','audio')), task TEXT NOT NULL, state TEXT NOT NULL,
 dedup_key TEXT NOT NULL UNIQUE, priority INTEGER NOT NULL DEFAULT 0, attempts INTEGER NOT NULL DEFAULT 0,
 lease_until INTEGER, input_revision INTEGER, payload TEXT NOT NULL CHECK(json_valid(payload)),
 checkpoint TEXT CHECK(json_valid(checkpoint)), last_error TEXT
) STRICT;
CREATE INDEX next_job ON jobs(queue,state,priority DESC,id);
CREATE TABLE job_deps (
 job_id INTEGER NOT NULL REFERENCES jobs, requires INTEGER NOT NULL REFERENCES jobs,
 PRIMARY KEY(job_id,requires), CHECK(job_id<>requires)
) STRICT, WITHOUT ROWID;
CREATE TABLE gpu_owner (
 slot INTEGER PRIMARY KEY CHECK(slot=1), owner TEXT NOT NULL, generation INTEGER NOT NULL,
 phase TEXT NOT NULL, lease_until INTEGER NOT NULL
) STRICT;
CREATE TABLE sync_queue (
 target INTEGER NOT NULL REFERENCES objects, destination TEXT NOT NULL, revision INTEGER NOT NULL,
 status TEXT NOT NULL, last_error TEXT, PRIMARY KEY(target,destination)
) STRICT, WITHOUT ROWID;
CREATE TABLE log_cursors (
 destination TEXT PRIMARY KEY, exported_seq INTEGER NOT NULL DEFAULT 0, verified_ms INTEGER, error TEXT
) STRICT, WITHOUT ROWID;
CREATE TABLE backups (
 id INTEGER PRIMARY KEY REFERENCES objects, kind TEXT NOT NULL CHECK(kind IN ('original','keep','sqlite','portable')),
 batch_id INTEGER REFERENCES batches, destination TEXT NOT NULL, state TEXT NOT NULL, last_seq INTEGER,
 created_ms INTEGER NOT NULL, remind_ms INTEGER, verified_ms INTEGER, cleared_seq INTEGER REFERENCES decisions,
 CHECK(kind NOT IN ('original','keep') OR state<>'cleared' OR cleared_seq IS NOT NULL)
) STRICT;
CREATE TABLE backup_files (
 backup_id INTEGER NOT NULL REFERENCES backups, rel_path TEXT NOT NULL, original_path TEXT,
 bytes INTEGER NOT NULL CHECK(bytes>=0), sha256 BLOB NOT NULL CHECK(length(sha256)=32), verified_ms INTEGER,
 PRIMARY KEY(backup_id,rel_path)
) STRICT, WITHOUT ROWID;
CREATE TABLE retention (
 backup_id INTEGER NOT NULL REFERENCES backups, policy TEXT NOT NULL, until_ms INTEGER,
 PRIMARY KEY(backup_id,policy)
) STRICT, WITHOUT ROWID;
CREATE TABLE findings (
 id INTEGER PRIMARY KEY, batch_id INTEGER NOT NULL REFERENCES batches, target INTEGER NOT NULL REFERENCES objects,
 code TEXT NOT NULL, expected TEXT, observed TEXT, detected_ms INTEGER NOT NULL, resolved_ms INTEGER
) STRICT;
CREATE INDEX open_findings ON findings(code,target) WHERE resolved_ms IS NULL;

-- Guard the type of registered objects. Subtype keys are permanent.
CREATE TRIGGER type_libraries BEFORE INSERT ON libraries WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'library'
BEGIN SELECT RAISE(ABORT,'wrong object kind: library'); END;
CREATE TRIGGER key_libraries BEFORE UPDATE OF id ON libraries WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_release_groups BEFORE INSERT ON release_groups WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'release_group'
BEGIN SELECT RAISE(ABORT,'wrong object kind: release_group'); END;
CREATE TRIGGER key_release_groups BEFORE UPDATE OF id ON release_groups WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_releases BEFORE INSERT ON releases WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'release'
BEGIN SELECT RAISE(ABORT,'wrong object kind: release'); END;
CREATE TRIGGER key_releases BEFORE UPDATE OF id ON releases WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_copies BEFORE INSERT ON copies WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'copy'
BEGIN SELECT RAISE(ABORT,'wrong object kind: copy'); END;
CREATE TRIGGER key_copies BEFORE UPDATE OF id ON copies WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_songs BEFORE INSERT ON songs WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'song'
BEGIN SELECT RAISE(ABORT,'wrong object kind: song'); END;
CREATE TRIGGER key_songs BEFORE UPDATE OF id ON songs WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_recordings BEFORE INSERT ON recordings WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'recording'
BEGIN SELECT RAISE(ABORT,'wrong object kind: recording'); END;
CREATE TRIGGER key_recordings BEFORE UPDATE OF id ON recordings WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_tracks BEFORE INSERT ON tracks WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'track'
BEGIN SELECT RAISE(ABORT,'wrong object kind: track'); END;
CREATE TRIGGER key_tracks BEFORE UPDATE OF id ON tracks WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_files BEFORE INSERT ON files WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'file'
BEGIN SELECT RAISE(ABORT,'wrong object kind: file'); END;
CREATE TRIGGER key_files BEFORE UPDATE OF id ON files WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_entities BEFORE INSERT ON entities WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'entity'
BEGIN SELECT RAISE(ABORT,'wrong object kind: entity'); END;
CREATE TRIGGER key_entities BEFORE UPDATE OF id ON entities WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_works BEFORE INSERT ON works WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'work'
BEGIN SELECT RAISE(ABORT,'wrong object kind: work'); END;
CREATE TRIGGER key_works BEFORE UPDATE OF id ON works WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_franchises BEFORE INSERT ON franchises WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'franchise'
BEGIN SELECT RAISE(ABORT,'wrong object kind: franchise'); END;
CREATE TRIGGER key_franchises BEFORE UPDATE OF id ON franchises WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_links BEFORE INSERT ON links WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'link'
BEGIN SELECT RAISE(ABORT,'wrong object kind: link'); END;
CREATE TRIGGER key_links BEFORE UPDATE OF id ON links WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_credits BEFORE INSERT ON credits WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'credit'
BEGIN SELECT RAISE(ABORT,'wrong object kind: credit'); END;
CREATE TRIGGER key_credits BEFORE UPDATE OF id ON credits WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_work_usages BEFORE INSERT ON work_usages WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'usage'
BEGIN SELECT RAISE(ABORT,'wrong object kind: usage'); END;
CREATE TRIGGER key_work_usages BEFORE UPDATE OF id ON work_usages WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_artworks BEFORE INSERT ON artworks WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'art'
BEGIN SELECT RAISE(ABORT,'wrong object kind: art'); END;
CREATE TRIGGER key_artworks BEFORE UPDATE OF id ON artworks WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_playlists BEFORE INSERT ON playlists WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'playlist'
BEGIN SELECT RAISE(ABORT,'wrong object kind: playlist'); END;
CREATE TRIGGER key_playlists BEFORE UPDATE OF id ON playlists WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_batches BEFORE INSERT ON batches WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'batch'
BEGIN SELECT RAISE(ABORT,'wrong object kind: batch'); END;
CREATE TRIGGER key_batches BEFORE UPDATE OF id ON batches WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_plans BEFORE INSERT ON plans WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'plan'
BEGIN SELECT RAISE(ABORT,'wrong object kind: plan'); END;
CREATE TRIGGER key_plans BEFORE UPDATE OF id ON plans WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_jobs BEFORE INSERT ON jobs WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'job'
BEGIN SELECT RAISE(ABORT,'wrong object kind: job'); END;
CREATE TRIGGER key_jobs BEFORE UPDATE OF id ON jobs WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_rules BEFORE INSERT ON rules WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'rule'
BEGIN SELECT RAISE(ABORT,'wrong object kind: rule'); END;
CREATE TRIGGER key_rules BEFORE UPDATE OF id ON rules WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_candidates BEFORE INSERT ON candidates WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'candidate'
BEGIN SELECT RAISE(ABORT,'wrong object kind: candidate'); END;
CREATE TRIGGER key_candidates BEFORE UPDATE OF id ON candidates WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_backups BEFORE INSERT ON backups WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'backup'
BEGIN SELECT RAISE(ABORT,'wrong object kind: backup'); END;
CREATE TRIGGER key_backups BEFORE UPDATE OF id ON backups WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER type_bans BEFORE INSERT ON bans WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'ban'
BEGIN SELECT RAISE(ABORT,'wrong object kind: ban'); END;
CREATE TRIGGER key_bans BEFORE UPDATE OF id ON bans WHEN OLD.id<>NEW.id BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER check_audio_INSERT BEFORE INSERT ON audio BEGIN
 SELECT CASE WHEN (SELECT kind FROM files WHERE id=NEW.file_id)<>'audio' THEN RAISE(ABORT,'not audio') END;
 SELECT CASE WHEN EXISTS(SELECT 1 FROM copy_tracks WHERE file_id=NEW.file_id AND end_sample>NEW.sample_count) THEN RAISE(ABORT,'truncated audio') END;
END;
CREATE TRIGGER check_audio_UPDATE BEFORE UPDATE ON audio BEGIN
 SELECT CASE WHEN (SELECT kind FROM files WHERE id=NEW.file_id)<>'audio' THEN RAISE(ABORT,'not audio') END;
 SELECT CASE WHEN EXISTS(SELECT 1 FROM copy_tracks WHERE file_id=NEW.file_id AND end_sample>NEW.sample_count) THEN RAISE(ABORT,'truncated audio') END;
END;
CREATE TRIGGER check_copy_tracks_INSERT BEFORE INSERT ON copy_tracks BEGIN
 SELECT CASE WHEN NEW.end_sample>(SELECT sample_count FROM audio WHERE file_id=NEW.file_id)
 OR EXISTS(SELECT 1 FROM copy_tracks WHERE file_id=NEW.file_id AND start_sample<NEW.end_sample AND end_sample>NEW.start_sample )
 THEN RAISE(ABORT,'invalid segment') END;
END;
CREATE TRIGGER check_copy_tracks_UPDATE BEFORE UPDATE ON copy_tracks BEGIN
 SELECT CASE WHEN NEW.end_sample>(SELECT sample_count FROM audio WHERE file_id=NEW.file_id)
 OR EXISTS(SELECT 1 FROM copy_tracks WHERE file_id=NEW.file_id AND start_sample<NEW.end_sample AND end_sample>NEW.start_sample AND NOT (copy_id=OLD.copy_id AND track_id=OLD.track_id))
 THEN RAISE(ABORT,'invalid segment') END;
END;
CREATE TRIGGER check_links_INSERT BEFORE INSERT ON links BEGIN
 SELECT CASE WHEN NEW.kind IN ('contains','subunit') AND NEW.status='confirmed' AND EXISTS(
  WITH RECURSIVE children(n) AS (SELECT NEW.dst UNION SELECT l.dst FROM links l JOIN children c ON c.n=l.src
    WHERE l.kind=NEW.kind AND l.status='confirmed' AND l.id<>NEW.id)
  SELECT 1 FROM children WHERE n=NEW.src) THEN RAISE(ABORT,'cycle') END;
END;
CREATE TRIGGER check_links_UPDATE BEFORE UPDATE ON links BEGIN
 SELECT CASE WHEN NEW.kind IN ('contains','subunit') AND NEW.status='confirmed' AND EXISTS(
  WITH RECURSIVE children(n) AS (SELECT NEW.dst UNION SELECT l.dst FROM links l JOIN children c ON c.n=l.src
    WHERE l.kind=NEW.kind AND l.status='confirmed' AND l.id<>NEW.id)
  SELECT 1 FROM children WHERE n=NEW.src) THEN RAISE(ABORT,'cycle') END;
END;
CREATE TRIGGER lrc_type_INSERT BEFORE INSERT ON track_lrc
WHEN (SELECT kind FROM files WHERE id=NEW.lrc_file_id) IS NOT 'lrc'
BEGIN SELECT RAISE(ABORT,'expected LRC file'); END;
CREATE TRIGGER lrc_type_UPDATE BEFORE UPDATE ON track_lrc
WHEN (SELECT kind FROM files WHERE id=NEW.lrc_file_id) IS NOT 'lrc'
BEGIN SELECT RAISE(ABORT,'expected LRC file'); END;
CREATE TRIGGER check_plans_INSERT BEFORE INSERT ON plans BEGIN
 SELECT CASE WHEN NEW.state IN ('approved','executing','committed') AND EXISTS(
 SELECT 1 FROM batches WHERE id=NEW.batch_id AND (mode='dry_run' OR (mode='conservative' AND NEW.approval_seq IS NULL)))
 THEN RAISE(ABORT,'batch not authorized') END;
END;
CREATE TRIGGER check_plans_UPDATE BEFORE UPDATE ON plans BEGIN
 SELECT CASE WHEN NEW.state IN ('approved','executing','committed') AND EXISTS(
 SELECT 1 FROM batches WHERE id=NEW.batch_id AND (mode='dry_run' OR (mode='conservative' AND NEW.approval_seq IS NULL)))
 THEN RAISE(ABORT,'batch not authorized') END;
END;

CREATE TRIGGER check_file_audio BEFORE INSERT ON audio
WHEN (SELECT kind FROM files WHERE id=NEW.file_id) IS NOT 'audio'
BEGIN SELECT RAISE(ABORT,'not audio'); END;
CREATE TRIGGER fixed_file_type BEFORE UPDATE OF kind ON files WHEN OLD.kind<>NEW.kind
BEGIN SELECT RAISE(ABORT,'immutable file type'); END;
CREATE TRIGGER audio_bounds BEFORE UPDATE OF sample_count,file_id ON audio
WHEN NEW.file_id<>OLD.file_id OR EXISTS(SELECT 1 FROM copy_tracks WHERE file_id=OLD.file_id AND end_sample>NEW.sample_count)
BEGIN SELECT RAISE(ABORT,'invalid audio update'); END;
CREATE TRIGGER type_edges_INSERT BEFORE INSERT ON links
WHEN (NEW.kind='contains' AND (NOT EXISTS(SELECT 1 FROM franchises WHERE id=NEW.src)
 OR NOT EXISTS(SELECT 1 FROM franchises WHERE id=NEW.dst)))
 OR (NEW.kind='subunit' AND (NOT EXISTS(SELECT 1 FROM entities WHERE id=NEW.src AND kind='group')
 OR NOT EXISTS(SELECT 1 FROM entities WHERE id=NEW.dst AND kind='group')))
BEGIN SELECT RAISE(ABORT,'invalid hierarchy endpoints'); END;
CREATE TRIGGER cue_type_INSERT BEFORE INSERT ON copy_tracks
WHEN NEW.cue_file_id IS NOT NULL AND (SELECT kind FROM files WHERE id=NEW.cue_file_id) IS NOT 'cue'
BEGIN SELECT RAISE(ABORT,'not cue'); END;
CREATE TRIGGER type_edges_UPDATE BEFORE UPDATE ON links
WHEN (NEW.kind='contains' AND (NOT EXISTS(SELECT 1 FROM franchises WHERE id=NEW.src)
 OR NOT EXISTS(SELECT 1 FROM franchises WHERE id=NEW.dst)))
 OR (NEW.kind='subunit' AND (NOT EXISTS(SELECT 1 FROM entities WHERE id=NEW.src AND kind='group')
 OR NOT EXISTS(SELECT 1 FROM entities WHERE id=NEW.dst AND kind='group')))
BEGIN SELECT RAISE(ABORT,'invalid hierarchy endpoints'); END;
CREATE TRIGGER cue_type_UPDATE BEFORE UPDATE ON copy_tracks
WHEN NEW.cue_file_id IS NOT NULL AND (SELECT kind FROM files WHERE id=NEW.cue_file_id) IS NOT 'cue'
BEGIN SELECT RAISE(ABORT,'not cue'); END;
PRAGMA user_version=1;
COMMIT;
