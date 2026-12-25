-- EX_Musica physical design draft 8. Run once on an EMPTY musica.db.
-- Enable foreign keys on every connection. All timestamps are UTC epoch ms.
PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
BEGIN;
-- Public identity for all referenceable catalog and workflow objects.
CREATE TABLE objects (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 kind TEXT NOT NULL CHECK(kind IN ('library','release_group','release','copy','song',
 'recording','track','file','entity','work','franchise','link','credit','usage',
 'art','playlist','saved_query','quality_profile','batch','plan','maintenance','job','rule','candidate','backup','ban')),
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
 identity_status TEXT NOT NULL DEFAULT 'provisional'
 CHECK(identity_status IN ('provisional','unresolved','confirmed')),
 CHECK(identity_status<>'unresolved' OR group_id IS NOT NULL),
 CHECK(identity_status='confirmed' OR
       (edition IS NULL AND catalog_no IS NULL AND barcode IS NULL AND media IS NULL)),
 CHECK(release_date IS NULL OR release_date GLOB '[0-9][0-9][0-9][0-9]' OR
 release_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' OR
 release_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]')
) STRICT;
CREATE INDEX releases_group ON releases(group_id);
CREATE INDEX pending_editions ON releases(group_id,id) WHERE identity_status='unresolved';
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
-- Source reliability is independent of the AI provider that located a source.
CREATE TABLE source_profiles (
 provider TEXT PRIMARY KEY, kind TEXT NOT NULL,
 grade TEXT NOT NULL CHECK(grade IN ('S','A','B','C','D','E')),
 enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1))
) STRICT, WITHOUT ROWID;
CREATE TABLE source_field_policies (
 provider TEXT NOT NULL REFERENCES source_profiles, field TEXT NOT NULL,
 grade TEXT NOT NULL CHECK(grade IN ('S','A','B','C','D','E')),
 policy_revision INTEGER NOT NULL CHECK(policy_revision>0),
 PRIMARY KEY(provider,field)
) STRICT, WITHOUT ROWID;
CREATE TABLE sources (
 id INTEGER PRIMARY KEY, provider TEXT NOT NULL REFERENCES source_profiles, item_key TEXT NOT NULL, url TEXT, fetched_ms INTEGER NOT NULL,
 UNIQUE(provider,item_key)
) STRICT;
-- Separate dates for the same product. Dates retain the precision of the source.
CREATE TABLE release_events (
 release_id INTEGER NOT NULL REFERENCES releases, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
 kind TEXT NOT NULL CHECK(kind IN ('debut','physical','digital','consignment','resale')),
 event_date TEXT, name TEXT, region TEXT, source_id INTEGER REFERENCES sources,
 CHECK(event_date IS NOT NULL OR name IS NOT NULL), PRIMARY KEY(release_id,ordinal)
) STRICT, WITHOUT ROWID;
-- Endpoints and credentials live in machine configuration, not in backups.
CREATE TABLE ai_providers (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 mode TEXT NOT NULL CHECK(mode IN ('local','api','agent')),
 adapter TEXT NOT NULL, config_ref TEXT NOT NULL UNIQUE, model TEXT,
 enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0,1)),
 capabilities TEXT NOT NULL DEFAULT '{}' CHECK(json_valid(capabilities) AND json_type(capabilities)='object'),
 UNIQUE(id,mode)
) STRICT;
CREATE TABLE candidates (
 id INTEGER PRIMARY KEY REFERENCES objects, target INTEGER NOT NULL REFERENCES objects,
 run_id INTEGER REFERENCES ai_runs, claim_state TEXT CHECK(claim_state IN
 ('supported','inferred','ambiguous','conflicting','unknown','not_applicable')),
 domain TEXT NOT NULL, source_id INTEGER REFERENCES sources, payload TEXT NOT NULL CHECK(json_valid(payload)),
 rationale TEXT, score REAL CHECK(score BETWEEN 0 AND 1),
 state TEXT NOT NULL CHECK(state IN ('new','review','accepted','rejected','stale')),
 CHECK(run_id IS NULL OR claim_state IS NOT NULL)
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
CREATE INDEX decision_reversals ON decisions(reverses) WHERE reverses IS NOT NULL;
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
 origin TEXT NOT NULL CHECK(origin IN ('local','web','manual','asr','ocr','external')),
 text_state TEXT NOT NULL CHECK(text_state IN ('auto','human','external')),
 timing_state TEXT NOT NULL CHECK(timing_state IN ('auto','human','external')),
 locked INTEGER NOT NULL DEFAULT 0 CHECK(locked IN (0,1)),
 PRIMARY KEY(copy_id,track_id), FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 FOREIGN KEY(lrc_file_id,copy_id) REFERENCES files(id,copy_id),
 CHECK(origin NOT IN ('asr','ocr') OR text_state='human'),
 CHECK((text_state<>'external' AND timing_state<>'external') OR (origin='external' AND locked=1))
) STRICT, WITHOUT ROWID;
CREATE INDEX lrc_by_track ON track_lrc(track_id);
CREATE TABLE artworks (
 id INTEGER PRIMARY KEY REFERENCES objects, copy_id INTEGER NOT NULL REFERENCES copies, source_id INTEGER REFERENCES sources,
 file_id INTEGER, sha256 BLOB NOT NULL CHECK(length(sha256)=32), phash BLOB, width INTEGER CHECK(width>0),
 height INTEGER CHECK(height>0), status TEXT NOT NULL CHECK(status IN ('candidate','approved','rejected','previous')),
 scope TEXT NOT NULL DEFAULT 'unknown' CHECK(scope IN ('unknown','existing','shared','edition')),
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id), CHECK(status<>'approved' OR file_id IS NOT NULL)
) STRICT;
CREATE UNIQUE INDEX approved_art ON artworks(copy_id) WHERE status='approved';
-- User aliases are search inputs, never canonical names or audio tags.
CREATE TABLE search_aliases (
 target INTEGER NOT NULL REFERENCES objects, alias TEXT NOT NULL CHECK(length(trim(alias))>0),
 normalized TEXT NOT NULL CHECK(length(normalized)>0), created_ms INTEGER NOT NULL,
 PRIMARY KEY(target,alias)
) STRICT, WITHOUT ROWID;
CREATE INDEX alias_lookup ON search_aliases(normalized,target);
CREATE TABLE query_history (
 session_uuid BLOB NOT NULL CHECK(length(session_uuid)=16), turn INTEGER NOT NULL CHECK(turn>0),
 parent_turn INTEGER CHECK(parent_turn>0 AND parent_turn<turn),
 entry TEXT NOT NULL CHECK(entry IN ('quick','builder','natural')), prompt TEXT,
 query_version INTEGER NOT NULL CHECK(query_version>0),
 query_json TEXT NOT NULL CHECK(json_valid(query_json) AND json_type(query_json)='object'),
 created_ms INTEGER NOT NULL, result_count INTEGER CHECK(result_count>=0),
 PRIMARY KEY(session_uuid,turn), FOREIGN KEY(session_uuid,parent_turn) REFERENCES query_history
) STRICT, WITHOUT ROWID;
CREATE TABLE saved_queries (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL,
 purpose TEXT NOT NULL CHECK(purpose IN ('music','maintenance')), prompt TEXT,
 query_version INTEGER NOT NULL CHECK(query_version>0),
 query_json TEXT NOT NULL CHECK(json_valid(query_json) AND json_type(query_json)='object')
) STRICT;
CREATE TABLE quality_profiles (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL,
 preset TEXT NOT NULL CHECK(preset IN ('balanced','spec','original','album','lyrics','custom')),
 policy_version INTEGER NOT NULL CHECK(policy_version>0),
 policy_json TEXT NOT NULL CHECK(json_valid(policy_json) AND json_type(policy_json)='object')
) STRICT;
-- Optional per-track evidence. Only the current sample range under the same PCM profile is usable.
CREATE TABLE quality_assessments (
 copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL, file_id INTEGER NOT NULL,
 pcm_hash BLOB NOT NULL CHECK(length(pcm_hash)=32), hash_profile TEXT NOT NULL,
 start_sample INTEGER NOT NULL CHECK(start_sample>=0), end_sample INTEGER NOT NULL CHECK(end_sample>start_sample),
 source_quality TEXT NOT NULL CHECK(source_quality IN ('unknown','reliable_lossless','lossy','suspected_lossy')),
 upsampling TEXT NOT NULL CHECK(upsampling IN ('unknown','suspected','confirmed','ruled_out')),
 effective_bits INTEGER CHECK(effective_bits>0), basis_json TEXT NOT NULL
 CHECK(json_valid(basis_json) AND json_type(basis_json)='object' AND json(basis_json)<>'{}'),
 assessed_ms INTEGER NOT NULL, decision_seq INTEGER REFERENCES decisions,
 PRIMARY KEY(copy_id,track_id), FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id)
) STRICT, WITHOUT ROWID;
CREATE VIEW current_quality AS
 SELECT q.* FROM quality_assessments q JOIN copy_tracks ct USING(copy_id,track_id,file_id,start_sample,end_sample)
 JOIN audio a ON a.file_id=q.file_id AND a.pcm_hash=q.pcm_hash AND a.hash_profile=q.hash_profile
 WHERE q.effective_bits IS NULL OR q.effective_bits<=a.bits;
CREATE TRIGGER quality_input AFTER INSERT ON quality_assessments
WHEN NOT EXISTS(SELECT 1 FROM current_quality WHERE copy_id=NEW.copy_id AND track_id=NEW.track_id)
BEGIN SELECT RAISE(ABORT,'invalid quality input'); END;
CREATE TRIGGER fixed_quality BEFORE UPDATE ON quality_assessments
BEGIN SELECT RAISE(ABORT,'replace assessment with evidence'); END;
CREATE TABLE playlists (
 id INTEGER PRIMARY KEY REFERENCES objects, name TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('static','smart')),
 prompt TEXT, query_version INTEGER CHECK(query_version>0),
 query_json TEXT CHECK(json_valid(query_json) AND json_type(query_json)='object'),
 profile_id INTEGER REFERENCES quality_profiles,
 scenario TEXT CHECK(scenario IN ('general','theme','character','album')),
 dedup TEXT CHECK(dedup IN ('none','recording','song','custom')),
 selection_scope TEXT CHECK(selection_scope IN ('strict','library')),
 dirty INTEGER NOT NULL DEFAULT 0 CHECK(dirty IN (0,1)),
 result_revision INTEGER NOT NULL DEFAULT 0 CHECK(result_revision>=0), refreshed_ms INTEGER,
 CHECK((kind='static' AND query_version IS NULL AND query_json IS NULL AND profile_id IS NULL
        AND scenario IS NULL AND dedup IS NULL AND selection_scope IS NULL AND dirty=0)
    OR (kind='smart' AND query_version IS NOT NULL AND query_json IS NOT NULL AND profile_id IS NOT NULL
        AND scenario IS NOT NULL AND dedup IS NOT NULL AND selection_scope IS NOT NULL)),
 UNIQUE(id,kind)
) STRICT;
CREATE TABLE playlist_items (
 playlist_id INTEGER NOT NULL, list_kind TEXT NOT NULL CHECK(list_kind IN ('fixed','last_result')),
 owner_kind TEXT GENERATED ALWAYS AS (CASE list_kind WHEN 'fixed' THEN 'static' ELSE 'smart' END) VIRTUAL,
 position INTEGER NOT NULL CHECK(position>=0), copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL,
 file_id INTEGER NOT NULL, matched_track_id INTEGER REFERENCES tracks,
 PRIMARY KEY(playlist_id,position), FOREIGN KEY(playlist_id,owner_kind) REFERENCES playlists(id,kind),
 FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id)
) STRICT, WITHOUT ROWID;
CREATE TABLE playlist_overrides (
 id INTEGER PRIMARY KEY, playlist_id INTEGER NOT NULL,
 owner_kind TEXT NOT NULL DEFAULT 'smart' CHECK(owner_kind='smart'),
 action TEXT NOT NULL CHECK(action IN ('include','exclude','pin','position')),
 scope TEXT NOT NULL CHECK(scope IN ('file','track','recording','song')),
 file_id INTEGER REFERENCES audio(file_id), track_id INTEGER REFERENCES tracks,
 recording_id INTEGER REFERENCES recordings, song_id INTEGER REFERENCES songs,
 position INTEGER CHECK(position>=0), decision_seq INTEGER NOT NULL REFERENCES decisions,
 FOREIGN KEY(playlist_id,owner_kind) REFERENCES playlists(id,kind),
 CHECK((action='position')=(position IS NOT NULL)),
 CHECK(action<>'pin' OR scope='file'),
 CHECK((scope='file' AND file_id IS NOT NULL AND track_id IS NOT NULL AND recording_id IS NULL AND song_id IS NULL)
    OR (scope='track' AND file_id IS NULL AND track_id IS NOT NULL AND recording_id IS NULL AND song_id IS NULL)
    OR (scope='recording' AND file_id IS NULL AND track_id IS NULL AND recording_id IS NOT NULL AND song_id IS NULL)
    OR (scope='song' AND file_id IS NULL AND track_id IS NULL AND recording_id IS NULL AND song_id IS NOT NULL)),
 UNIQUE(playlist_id,position)
) STRICT;
CREATE UNIQUE INDEX playlist_override_key ON playlist_overrides(
 playlist_id,scope,ifnull(file_id,0),ifnull(track_id,0),ifnull(recording_id,0),ifnull(song_id,0),
 CASE WHEN action IN ('include','exclude') THEN 'membership' ELSE action END);
CREATE TABLE playlist_dependencies (
 playlist_id INTEGER NOT NULL, owner_kind TEXT NOT NULL DEFAULT 'smart' CHECK(owner_kind='smart'),
 topic TEXT NOT NULL CHECK(length(topic)>0), target INTEGER REFERENCES objects,
 FOREIGN KEY(playlist_id,owner_kind) REFERENCES playlists(id,kind)
) STRICT;
CREATE UNIQUE INDEX dependency_lookup ON playlist_dependencies(topic,ifnull(target,0),playlist_id);
CREATE INDEX dependencies_by_list ON playlist_dependencies(playlist_id);
CREATE TABLE playlist_exports (
 id INTEGER PRIMARY KEY, playlist_id INTEGER REFERENCES playlists, library_id INTEGER REFERENCES libraries,
 destination TEXT NOT NULL CHECK(destination IN ('managed','temporary','user')),
 path TEXT NOT NULL, result_revision INTEGER NOT NULL CHECK(result_revision>=0),
 auto_update INTEGER NOT NULL DEFAULT 0 CHECK(auto_update IN (0,1)),
 state TEXT NOT NULL CHECK(state IN ('pending','ready','failed','stale')),
 sha256 BLOB CHECK(length(sha256)=32), exported_ms INTEGER, last_error TEXT,
 CHECK(destination<>'managed' OR (playlist_id IS NOT NULL AND library_id IS NOT NULL)),
 CHECK(destination='managed' OR auto_update=0),
 CHECK(state<>'ready' OR (sha256 IS NOT NULL AND exported_ms IS NOT NULL))
) STRICT;
CREATE UNIQUE INDEX managed_m3u8_path ON playlist_exports(library_id,path) WHERE destination='managed';
CREATE TRIGGER type_saved_queries BEFORE INSERT ON saved_queries
WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'saved_query'
BEGIN SELECT RAISE(ABORT,'wrong object kind: saved_query'); END;
CREATE TRIGGER type_quality_profiles BEFORE INSERT ON quality_profiles
WHEN (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'quality_profile'
BEGIN SELECT RAISE(ABORT,'wrong object kind: quality_profile'); END;
CREATE TRIGGER key_saved_queries BEFORE UPDATE OF id ON saved_queries
BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER key_quality_profiles BEFORE UPDATE OF id ON quality_profiles
BEGIN SELECT RAISE(ABORT,'immutable id'); END;
CREATE TRIGGER fixed_playlist_kind BEFORE UPDATE OF kind ON playlists WHEN OLD.kind<>NEW.kind
BEGIN SELECT RAISE(ABORT,'freeze into a new playlist'); END;
CREATE TRIGGER override_file BEFORE INSERT ON playlist_overrides
WHEN NEW.scope='file' AND NOT EXISTS(SELECT 1 FROM copy_tracks WHERE track_id=NEW.track_id AND file_id=NEW.file_id)
BEGIN SELECT RAISE(ABORT,'invalid override file'); END;
CREATE TRIGGER fixed_override BEFORE UPDATE ON playlist_overrides
BEGIN SELECT RAISE(ABORT,'replace override with decision'); END;
CREATE TRIGGER item_file BEFORE INSERT ON playlist_items
WHEN NOT EXISTS(SELECT 1 FROM copy_tracks WHERE copy_id=NEW.copy_id AND track_id=NEW.track_id AND file_id=NEW.file_id)
BEGIN SELECT RAISE(ABORT,'invalid playlist file'); END;
CREATE TRIGGER item_origin BEFORE INSERT ON playlist_items
WHEN NEW.matched_track_id IS NOT NULL AND NEW.matched_track_id<>NEW.track_id AND NOT EXISTS(
 SELECT 1 FROM tracks m JOIN tracks t ON t.recording_id=m.recording_id
 WHERE m.id=NEW.matched_track_id AND t.id=NEW.track_id)
BEGIN SELECT RAISE(ABORT,'different recording'); END;
CREATE TRIGGER fixed_item BEFORE UPDATE OF playlist_id,list_kind,copy_id,track_id,file_id,matched_track_id ON playlist_items
BEGIN SELECT RAISE(ABORT,'replace item explicitly'); END;
-- Smart refresh replaces last_result only. A file exclusion is scoped to the CUE subtrack.
CREATE TRIGGER smart_selection BEFORE INSERT ON playlist_items WHEN NEW.list_kind='last_result'
BEGIN
 SELECT CASE WHEN EXISTS(
   SELECT 1 FROM playlist_overrides o JOIN tracks t ON t.id=NEW.track_id
   LEFT JOIN recordings r ON r.id=t.recording_id
   WHERE o.playlist_id=NEW.playlist_id AND o.action='exclude' AND
    ((o.scope='file' AND o.track_id=t.id AND o.file_id=NEW.file_id) OR
     (o.scope='track' AND o.track_id=t.id) OR o.recording_id=r.id OR o.song_id=r.song_id))
 THEN RAISE(ABORT,'excluded playlist item') END;
 SELECT CASE WHEN EXISTS(
   SELECT 1 FROM playlist_overrides o JOIN playlists p ON p.id=o.playlist_id
   JOIN tracks pin ON pin.id=o.track_id JOIN tracks t ON t.id=NEW.track_id
   WHERE p.id=NEW.playlist_id AND o.action='pin'
   AND (pin.id=t.id OR (p.dedup IN ('recording','song') AND pin.recording_id=t.recording_id)
        OR (p.dedup='song' AND EXISTS(
          SELECT 1 FROM recordings a JOIN recordings b ON a.song_id=b.song_id
          WHERE a.id=pin.recording_id AND b.id=t.recording_id)))
   AND (o.file_id<>NEW.file_id OR pin.id<>t.id))
 THEN RAISE(ABORT,'pinned playlist item') END;
END;

-- Import, durable operations and scheduling.
CREATE TABLE inboxes (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16), root TEXT NOT NULL UNIQUE,
 watch INTEGER NOT NULL CHECK(watch IN (0,1)), stable_seconds INTEGER NOT NULL DEFAULT 120 CHECK(stable_seconds>=0),
 import_mode TEXT NOT NULL DEFAULT 'inherit' CHECK(import_mode IN ('inherit','conservative','standard'))
) STRICT;
CREATE TABLE rules (
 id INTEGER PRIMARY KEY REFERENCES objects, inbox_id INTEGER REFERENCES inboxes, priority INTEGER NOT NULL,
 enabled INTEGER NOT NULL CHECK(enabled IN (0,1)), rule_json TEXT NOT NULL CHECK(json_valid(rule_json)),
 approval_seq INTEGER REFERENCES decisions, CHECK(enabled=0 OR approval_seq IS NOT NULL)
) STRICT;
CREATE TRIGGER approve_rule_insert BEFORE INSERT ON rules
WHEN NEW.enabled=1 AND NOT EXISTS(SELECT 1 FROM decisions d WHERE d.seq=NEW.approval_seq
 AND d.target=NEW.id AND d.action='approve_rule' AND d.actor='user'
 AND NOT EXISTS(SELECT 1 FROM decisions u WHERE u.reverses=d.seq))
BEGIN SELECT RAISE(ABORT,'rule not approved'); END;
CREATE TRIGGER approve_rule_update BEFORE UPDATE ON rules
WHEN NEW.enabled=1 AND ((NEW.rule_json<>OLD.rule_json OR NEW.inbox_id IS NOT OLD.inbox_id)
 AND NEW.approval_seq IS OLD.approval_seq OR NOT EXISTS(
 SELECT 1 FROM decisions d WHERE d.seq=NEW.approval_seq AND d.target=NEW.id
 AND d.action='approve_rule' AND d.actor='user'
 AND NOT EXISTS(SELECT 1 FROM decisions u WHERE u.reverses=d.seq)))
BEGIN SELECT RAISE(ABORT,'rule not approved'); END;
CREATE TABLE settings (
 name TEXT PRIMARY KEY, value_json TEXT NOT NULL CHECK(json_valid(value_json))
) STRICT, WITHOUT ROWID;
CREATE TABLE batches (
 id INTEGER PRIMARY KEY REFERENCES objects, mode TEXT NOT NULL CHECK(mode IN ('dry_run','conservative','standard','verify','restore')),
 name TEXT CHECK(length(trim(name))>0),
 origin TEXT NOT NULL DEFAULT 'manual' CHECK(origin IN ('history','inbox','manual','maintenance','system')),
 state TEXT NOT NULL, created_ms INTEGER NOT NULL, completed_ms INTEGER
) STRICT;
CREATE TABLE inputs (
 id INTEGER PRIMARY KEY, batch_id INTEGER NOT NULL REFERENCES batches, inbox_id INTEGER NOT NULL REFERENCES inboxes,
 path_key TEXT NOT NULL, rel_path TEXT NOT NULL, bytes INTEGER NOT NULL CHECK(bytes>=0), mtime_ms INTEGER NOT NULL,
 sha256 BLOB CHECK(length(sha256)=32), archive_parent INTEGER REFERENCES inputs, state TEXT NOT NULL,
 original_metadata TEXT CHECK(json_valid(original_metadata)),
 UNIQUE(batch_id,inbox_id,path_key)
) STRICT;
CREATE TABLE plans (
 id INTEGER PRIMARY KEY REFERENCES objects, batch_id INTEGER NOT NULL REFERENCES batches, copy_id INTEGER REFERENCES copies,
 target_library INTEGER NOT NULL REFERENCES libraries, target_dir TEXT NOT NULL, snapshot_hash BLOB NOT NULL CHECK(length(snapshot_hash)=32),
 risk TEXT NOT NULL CHECK(risk IN ('green','yellow','orange','red')), state TEXT NOT NULL,
 approval_seq INTEGER REFERENCES decisions, summary_json TEXT NOT NULL CHECK(json_valid(summary_json)),
 release_id INTEGER REFERENCES releases, validation_seq INTEGER REFERENCES decisions,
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
CREATE TRIGGER same_input_batch BEFORE INSERT ON plan_inputs
WHEN (SELECT batch_id FROM plans WHERE id=NEW.plan_id) IS NOT (SELECT batch_id FROM inputs WHERE id=NEW.input_id)
BEGIN SELECT RAISE(ABORT,'different input batch'); END;
CREATE TRIGGER immutable_input_link BEFORE UPDATE ON plan_inputs
BEGIN SELECT RAISE(ABORT,'replace input link'); END;
-- View state is local to a window, while user edits belong to the target.
CREATE TABLE ui_workspaces (
 window_key TEXT PRIMARY KEY CHECK(length(trim(window_key))>0),
 role TEXT NOT NULL CHECK(role IN ('main','inspector','compare','tasks')),
 batch_id INTEGER REFERENCES batches, focus_id INTEGER REFERENCES objects,
 revision INTEGER NOT NULL CHECK(revision>0), layout_version INTEGER NOT NULL CHECK(layout_version>0),
 state_json TEXT NOT NULL CHECK(json_valid(state_json) AND json_type(state_json)='object'),
 saved_ms INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
CREATE TRIGGER workspace_revision BEFORE UPDATE ON ui_workspaces
WHEN NEW.window_key<>OLD.window_key OR NEW.revision<>OLD.revision+1
BEGIN SELECT RAISE(ABORT,'stale workspace'); END;
CREATE TABLE review_edits (
 target INTEGER NOT NULL REFERENCES objects, revision INTEGER NOT NULL CHECK(revision>0),
 base_revision INTEGER NOT NULL CHECK(base_revision>0),
 group_uuid BLOB NOT NULL CHECK(length(group_uuid)=16),
 action TEXT NOT NULL CHECK(action IN ('edit','undo','redo','discard','applied')),
 changes_json TEXT NOT NULL CHECK(json_valid(changes_json) AND json_type(changes_json)='array'),
 created_ms INTEGER NOT NULL, PRIMARY KEY(target,revision), UNIQUE(group_uuid,target),
 CHECK((action IN ('discard','applied'))=(json_array_length(changes_json)=0))
) STRICT, WITHOUT ROWID;
CREATE TRIGGER append_edit BEFORE INSERT ON review_edits
WHEN NEW.revision<>1+coalesce((SELECT max(revision) FROM review_edits WHERE target=NEW.target),0)
 OR NOT EXISTS(SELECT 1 FROM objects WHERE id=NEW.target AND revision=NEW.base_revision AND retired_ms IS NULL)
 OR EXISTS(SELECT 1 FROM plans WHERE id=NEW.target AND state<>'draft')
 OR EXISTS(SELECT 1 FROM maintenance_plans WHERE id=NEW.target AND state<>'draft')
BEGIN SELECT RAISE(ABORT,'stale or frozen draft'); END;
CREATE TRIGGER fixed_edit BEFORE UPDATE ON review_edits
BEGIN SELECT RAISE(ABORT,'append a new edit'); END;
CREATE TRIGGER keep_edit BEFORE DELETE ON review_edits
BEGIN SELECT RAISE(ABORT,'append a new edit'); END;
CREATE TABLE review_holds (
 id INTEGER PRIMARY KEY, target INTEGER NOT NULL REFERENCES objects, note TEXT,
 wake_on TEXT NOT NULL CHECK(wake_on IN ('manual','date','evidence')),
 remind_ms INTEGER, created_ms INTEGER NOT NULL, released_ms INTEGER,
 CHECK((wake_on='date')=(remind_ms IS NOT NULL)), CHECK(remind_ms>=created_ms),
 CHECK(released_ms>=created_ms)
) STRICT;
CREATE UNIQUE INDEX one_current_hold ON review_holds(target) WHERE released_ms IS NULL;
CREATE INDEX due_holds ON review_holds(remind_ms) WHERE released_ms IS NULL AND wake_on='date';
CREATE VIEW pending_review AS
 SELECT target FROM review_holds WHERE released_ms IS NULL
 UNION ALL SELECT e.target FROM review_edits e WHERE e.action NOT IN ('discard','applied')
 AND e.revision=(SELECT max(revision) FROM review_edits WHERE target=e.target);
-- A batch may be submitted in multiple independent selections.
CREATE TABLE archive_runs (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 batch_id INTEGER NOT NULL REFERENCES batches, item_count INTEGER NOT NULL CHECK(item_count>0),
 created_ms INTEGER NOT NULL, sealed_ms INTEGER CHECK(sealed_ms>=created_ms)
) STRICT;
CREATE INDEX batch_runs ON archive_runs(batch_id,created_ms);
CREATE TABLE archive_run_items (
 run_id INTEGER NOT NULL REFERENCES archive_runs, plan_id INTEGER NOT NULL UNIQUE REFERENCES plans,
 position INTEGER NOT NULL CHECK(position>=0), snapshot_hash BLOB NOT NULL CHECK(length(snapshot_hash)=32),
 approval_seq INTEGER REFERENCES decisions, validation_seq INTEGER REFERENCES decisions,
 PRIMARY KEY(run_id,position)
) STRICT, WITHOUT ROWID;
CREATE TRIGGER new_run BEFORE INSERT ON archive_runs WHEN NEW.sealed_ms IS NOT NULL
BEGIN SELECT RAISE(ABORT,'new run must be open'); END;
CREATE TRIGGER add_run_item BEFORE INSERT ON archive_run_items
WHEN NOT EXISTS(SELECT 1 FROM plans p JOIN archive_runs r ON r.batch_id=p.batch_id
 WHERE r.id=NEW.run_id AND r.sealed_ms IS NULL AND NEW.position<r.item_count
 AND p.id=NEW.plan_id AND p.state='approved' AND p.snapshot_hash=NEW.snapshot_hash
 AND p.approval_seq IS NEW.approval_seq AND p.validation_seq IS NEW.validation_seq
 AND p.id IN (SELECT id FROM eligible_plans WHERE id=p.id))
BEGIN SELECT RAISE(ABORT,'invalid submission item'); END;
CREATE TRIGGER seal_run BEFORE UPDATE ON archive_runs
WHEN OLD.sealed_ms IS NOT NULL OR NEW.sealed_ms IS NULL OR OLD.id<>NEW.id OR OLD.uuid<>NEW.uuid
 OR OLD.created_ms<>NEW.created_ms OR OLD.batch_id<>NEW.batch_id OR OLD.item_count<>NEW.item_count
 OR OLD.item_count<>(SELECT count(*) FROM archive_run_items WHERE run_id=OLD.id)
BEGIN SELECT RAISE(ABORT,'incomplete or sealed run'); END;
CREATE TRIGGER immutable_run_item BEFORE UPDATE ON archive_run_items
BEGIN SELECT RAISE(ABORT,'frozen selection'); END;
CREATE TRIGGER keep_run_item BEFORE DELETE ON archive_run_items
BEGIN SELECT RAISE(ABORT,'frozen selection'); END;
-- One reproducible assessment per plan. Re-scoring creates a new plan.
CREATE TABLE match_assessments (
 plan_id INTEGER PRIMARY KEY REFERENCES plans, release_id INTEGER NOT NULL REFERENCES releases,
 snapshot_hash BLOB NOT NULL CHECK(length(snapshot_hash)=32),
 profile TEXT NOT NULL CHECK(profile IN ('commercial','doujin')), algorithm TEXT NOT NULL,
 album_score REAL CHECK(album_score BETWEEN 0 AND 1), coverage REAL NOT NULL CHECK(coverage BETWEEN 0 AND 1),
 runner_up REAL CHECK(runner_up BETWEEN 0 AND 1),
 margin REAL GENERATED ALWAYS AS (round(album_score-runner_up,8)) VIRTUAL,
 identity_status TEXT NOT NULL CHECK(identity_status IN ('provisional','unresolved','confirmed')),
 grouping_ok INTEGER NOT NULL CHECK(grouping_ok IN (0,1)),
 tracks_ok INTEGER NOT NULL CHECK(tracks_ok IN (0,1)),
 blockers TEXT NOT NULL CHECK(json_valid(blockers) AND json_type(blockers)='array'),
 factors TEXT NOT NULL CHECK(json_valid(factors) AND json_type(factors)='object'),
 CHECK(coverage>0 OR album_score IS NULL), UNIQUE(plan_id,release_id)
) STRICT;
-- Evidence is a located observation, reusable across tasks and independent of a plan.
CREATE TABLE evidence (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 source_id INTEGER REFERENCES sources, input_id INTEGER REFERENCES inputs, file_id INTEGER REFERENCES files,
 field TEXT NOT NULL, scope TEXT NOT NULL, locator TEXT NOT NULL CHECK(length(locator)>0),
 method TEXT NOT NULL, observed_ms INTEGER NOT NULL, content_hash BLOB NOT NULL CHECK(length(content_hash)=32),
 grade TEXT NOT NULL CHECK(grade IN ('S','A','B','C','D','E')),
 upstream_key TEXT NOT NULL CHECK(length(upstream_key)>0),
 summary TEXT NOT NULL,
 verification TEXT NOT NULL DEFAULT 'pending' CHECK(verification IN ('pending','verified','rejected','stale')),
 CHECK((source_id IS NOT NULL)+(input_id IS NOT NULL)+(file_id IS NOT NULL)=1)
) STRICT;
CREATE INDEX evidence_groups ON evidence(field,upstream_key);
CREATE INDEX source_evidence ON evidence(source_id,content_hash);
CREATE TABLE evidence_origins (
 evidence_id INTEGER NOT NULL REFERENCES evidence, upstream_id INTEGER NOT NULL REFERENCES evidence,
 relation TEXT NOT NULL CHECK(relation IN ('cites','reprint','derived','suspected')),
 PRIMARY KEY(evidence_id,upstream_id), CHECK(evidence_id<>upstream_id)
) STRICT, WITHOUT ROWID;
CREATE TRIGGER provenance_cycle BEFORE INSERT ON evidence_origins
WHEN EXISTS(WITH RECURSIVE roots(id) AS (
 SELECT NEW.upstream_id UNION SELECT o.upstream_id FROM roots JOIN evidence_origins o ON o.evidence_id=roots.id)
 SELECT 1 FROM roots WHERE id=NEW.evidence_id)
BEGIN SELECT RAISE(ABORT,'circular evidence'); END;
CREATE TRIGGER fixed_provenance BEFORE UPDATE OF evidence_id,upstream_id ON evidence_origins
BEGIN SELECT RAISE(ABORT,'replace provenance edge'); END;
CREATE TABLE candidate_evidence (
 candidate_id INTEGER NOT NULL REFERENCES candidates, evidence_id INTEGER NOT NULL REFERENCES evidence,
 directness TEXT NOT NULL CHECK(directness IN ('direct','indirect','speculative')),
 verdict TEXT NOT NULL CHECK(verdict IN ('support','contradict','neutral')),
 policy_revision INTEGER NOT NULL CHECK(policy_revision>0),
 PRIMARY KEY(candidate_id,evidence_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX evidence_claims ON candidate_evidence(evidence_id);
CREATE TABLE match_evidence (
 plan_id INTEGER NOT NULL REFERENCES match_assessments, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
 candidate_id INTEGER NOT NULL, evidence_id INTEGER NOT NULL, layer TEXT NOT NULL
 CHECK(layer IN ('grouping','album','edition','track','field')),
 PRIMARY KEY(plan_id,ordinal), UNIQUE(plan_id,candidate_id,evidence_id,layer),
 FOREIGN KEY(candidate_id,evidence_id) REFERENCES candidate_evidence
) STRICT, WITHOUT ROWID;
CREATE INDEX evidence_candidate ON match_evidence(candidate_id);
CREATE TRIGGER match_source BEFORE INSERT ON match_evidence
WHEN NOT EXISTS(SELECT 1 FROM candidates c JOIN evidence e ON e.id=NEW.evidence_id
 WHERE c.id=NEW.candidate_id AND c.target=NEW.plan_id AND
 (e.input_id IS NULL OR EXISTS(SELECT 1 FROM plan_inputs x WHERE x.plan_id=NEW.plan_id AND x.input_id=e.input_id)))
BEGIN SELECT RAISE(ABORT,'evidence outside plan'); END;
CREATE TRIGGER fixed_match_source BEFORE UPDATE ON match_evidence
BEGIN SELECT RAISE(ABORT,'replace evidence link'); END;

-- The selected document itself stays in the library, outside SQLite.
CREATE TABLE evidence_archives (
 uuid BLOB PRIMARY KEY CHECK(length(uuid)=16), library_id INTEGER NOT NULL REFERENCES libraries,
 evidence_id INTEGER NOT NULL REFERENCES evidence, decision_seq INTEGER NOT NULL REFERENCES decisions,
 rel_path TEXT GENERATED ALWAYS AS ('.musica/evidence/'||lower(hex(uuid))||'.bin') VIRTUAL,
 mime TEXT NOT NULL, bytes INTEGER NOT NULL CHECK(bytes>=0), sha256 BLOB NOT NULL CHECK(length(sha256)=32),
 saved_ms INTEGER NOT NULL, verified_ms INTEGER,
 state TEXT NOT NULL CHECK(state IN ('present','missing','changed','removed')),
 UNIQUE(library_id,evidence_id,sha256)
) STRICT, WITHOUT ROWID;
CREATE TRIGGER archive_consent BEFORE INSERT ON evidence_archives
WHEN NOT EXISTS(SELECT 1 FROM evidence e JOIN decisions d ON d.seq=NEW.decision_seq
 WHERE e.id=NEW.evidence_id AND e.source_id IS NOT NULL AND d.target=NEW.library_id
 AND d.actor='user' AND d.action='archive_evidence'
 AND json_extract(d.change_json,'$.evidence')=hex(e.uuid)
 AND json_extract(d.change_json,'$.sha256')=hex(NEW.sha256)
 AND NOT EXISTS(SELECT 1 FROM decisions u WHERE u.reverses=d.seq))
BEGIN SELECT RAISE(ABORT,'manual archive decision required'); END;
CREATE TRIGGER fixed_archive BEFORE UPDATE OF uuid,library_id,evidence_id,decision_seq,mime,bytes,sha256,saved_ms ON evidence_archives
BEGIN SELECT RAISE(ABORT,'archive identity is immutable'); END;
-- The proposed one-to-one assignment, including unmatched segments and missing tracks.
CREATE TABLE track_matches (
 plan_id INTEGER NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0), release_id INTEGER NOT NULL,
 input_id INTEGER, segment INTEGER NOT NULL DEFAULT 0 CHECK(segment>=0),
 track_id INTEGER, score REAL CHECK(score BETWEEN 0 AND 1), delta_ms INTEGER,
 state TEXT NOT NULL CHECK(state IN ('matched','ambiguous','extra','missing')),
 PRIMARY KEY(plan_id,ordinal), UNIQUE(plan_id,input_id,segment), UNIQUE(plan_id,track_id),
 FOREIGN KEY(plan_id,release_id) REFERENCES match_assessments(plan_id,release_id),
 FOREIGN KEY(plan_id,input_id) REFERENCES plan_inputs,
 FOREIGN KEY(track_id,release_id) REFERENCES tracks(id,release_id),
 CHECK((state IN ('matched','ambiguous') AND input_id IS NOT NULL AND track_id IS NOT NULL)
    OR (state='extra' AND input_id IS NOT NULL AND track_id IS NULL)
    OR (state='missing' AND input_id IS NULL AND track_id IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE TABLE operations (
 id INTEGER PRIMARY KEY, plan_id INTEGER REFERENCES plans, maintenance_id INTEGER REFERENCES maintenance_plans,
 step INTEGER NOT NULL, input_id INTEGER REFERENCES inputs,
 action TEXT NOT NULL, destination TEXT, state TEXT NOT NULL, result_hash BLOB CHECK(length(result_hash)=32),
 recovery_json TEXT NOT NULL CHECK(json_valid(recovery_json)), UNIQUE(plan_id,step), UNIQUE(maintenance_id,step),
 CHECK((plan_id IS NULL)<>(maintenance_id IS NULL))
) STRICT;
CREATE TABLE jobs (
 id INTEGER PRIMARY KEY REFERENCES objects, batch_id INTEGER REFERENCES batches, target INTEGER REFERENCES objects,
 queue TEXT NOT NULL CHECK(queue IN ('io','local','api','agent','audio')),
 provider_id INTEGER, route_revision INTEGER NOT NULL DEFAULT 1 CHECK(route_revision>0), task TEXT NOT NULL, state TEXT NOT NULL,
 dedup_key TEXT NOT NULL UNIQUE, priority INTEGER NOT NULL DEFAULT 3 CHECK(priority BETWEEN 0 AND 5),
 ready_ms INTEGER NOT NULL DEFAULT 0 CHECK(ready_ms>=0), wait_reason TEXT, retry_after_ms INTEGER,
 resume_policy TEXT NOT NULL DEFAULT 'confirm' CHECK(resume_policy IN ('safety','light','confirm','manual_audio')),
 attempts INTEGER NOT NULL DEFAULT 0 CHECK(attempts>=0), retries INTEGER NOT NULL DEFAULT 0 CHECK(retries>=0),
 input_revision INTEGER, payload TEXT NOT NULL CHECK(json_valid(payload)), last_error TEXT,
 CHECK(state IN ('pending','waiting_dependency','waiting_resource','waiting_network','waiting_user',
       'running','pausing','paused','retry_wait','recovering','completed','failed','cancelled','stale')),
 CHECK((state='retry_wait')=(retry_after_ms IS NOT NULL)),
 CHECK(state NOT IN ('waiting_dependency','waiting_resource','waiting_network','waiting_user','paused','retry_wait')
       OR coalesce(length(trim(wait_reason)),0)>0),
 CHECK((queue='audio')=(resume_policy='manual_audio')),
 CHECK((provider_id IS NOT NULL)=(queue IN ('local','api','agent'))),
 FOREIGN KEY(provider_id,queue) REFERENCES ai_providers(id,mode)
) STRICT;
CREATE INDEX next_job ON jobs(queue,state,priority,id);
CREATE INDEX retries_due ON jobs(retry_after_ms) WHERE state='retry_wait';
CREATE TRIGGER initial_job BEFORE INSERT ON jobs
WHEN NEW.state IN ('running','pausing') OR NEW.attempts<>0
BEGIN SELECT RAISE(ABORT,'worker claim required'); END;
CREATE TABLE ai_runs (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 job_id INTEGER NOT NULL REFERENCES jobs, provider_id INTEGER NOT NULL, mode TEXT NOT NULL,
 route_revision INTEGER NOT NULL CHECK(route_revision>0), attempt INTEGER NOT NULL CHECK(attempt>0),
 stage TEXT NOT NULL CHECK(stage IN ('primary','review')), model_id TEXT NOT NULL,
 prompt_version TEXT NOT NULL, policy_version TEXT NOT NULL, input_hash BLOB NOT NULL CHECK(length(input_hash)=32),
 exposure TEXT NOT NULL CHECK(exposure IN ('local','public_metadata','approved_subset')),
 session_ref TEXT, turn INTEGER NOT NULL DEFAULT 0 CHECK(turn>=0),
 state TEXT NOT NULL CHECK(state IN ('running','waiting_user','completed','failed','cancelled','stale')),
 started_ms INTEGER NOT NULL, finished_ms INTEGER,
 search_count INTEGER NOT NULL DEFAULT 0 CHECK(search_count>=0),
 input_tokens INTEGER CHECK(input_tokens>=0), output_tokens INTEGER CHECK(output_tokens>=0),
 cost_micros INTEGER CHECK(cost_micros>=0), currency TEXT, outcome TEXT,
 FOREIGN KEY(provider_id,mode) REFERENCES ai_providers(id,mode),
 UNIQUE(job_id,route_revision,stage,attempt),
 CHECK(mode='local' OR exposure<>'local'),
 CHECK(mode='agent' OR (state<>'waiting_user' AND session_ref IS NULL AND turn=0)),
 CHECK(cost_micros IS NULL OR currency IS NOT NULL)
) STRICT;
CREATE UNIQUE INDEX active_inference ON ai_runs(job_id) WHERE state IN ('running','waiting_user');
CREATE TRIGGER valid_route BEFORE INSERT ON ai_runs
WHEN NOT EXISTS(SELECT 1 FROM jobs j JOIN ai_providers p ON p.id=j.provider_id
 WHERE j.id=NEW.job_id AND j.provider_id=NEW.provider_id AND j.queue=NEW.mode AND p.enabled=1
 AND j.route_revision=NEW.route_revision)
BEGIN SELECT RAISE(ABORT,'unavailable AI route'); END;
CREATE TRIGGER switch_route BEFORE UPDATE OF queue,provider_id,route_revision ON jobs
WHEN (NEW.queue<>OLD.queue OR NEW.provider_id IS NOT OLD.provider_id OR NEW.route_revision<>OLD.route_revision)
 AND (NEW.route_revision<=OLD.route_revision OR EXISTS(
 SELECT 1 FROM ai_runs WHERE job_id=OLD.id AND state IN ('running','waiting_user')))
BEGIN SELECT RAISE(ABORT,'cancel active run and increase route revision'); END;
CREATE TRIGGER fixed_run BEFORE UPDATE OF uuid,job_id,provider_id,mode,route_revision,attempt,stage,model_id,
 prompt_version,policy_version,input_hash,exposure ON ai_runs
BEGIN SELECT RAISE(ABORT,'immutable run context'); END;
CREATE TRIGGER closed_run BEFORE UPDATE OF state ON ai_runs
WHEN OLD.state IN ('completed','failed','cancelled','stale') AND NEW.state<>OLD.state
BEGIN SELECT RAISE(ABORT,'closed AI run'); END;
CREATE VIEW current_ai_results AS
 SELECT r.id FROM ai_runs r JOIN jobs j ON j.id=r.job_id
 WHERE r.state='completed' AND j.provider_id=r.provider_id AND j.route_revision=r.route_revision
 AND NOT EXISTS(SELECT 1 FROM ai_runs newer WHERE newer.job_id=r.job_id
   AND newer.route_revision=r.route_revision AND newer.stage=r.stage AND newer.attempt>r.attempt);
CREATE TRIGGER candidate_run_insert BEFORE INSERT ON candidates
WHEN NEW.run_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM current_ai_results WHERE id=NEW.run_id)
BEGIN SELECT RAISE(ABORT,'stale AI result'); END;
CREATE TRIGGER candidate_run_fixed BEFORE UPDATE OF run_id,claim_state ON candidates
WHEN NEW.run_id IS NOT OLD.run_id OR NEW.claim_state IS NOT OLD.claim_state
BEGIN SELECT RAISE(ABORT,'immutable candidate origin'); END;
CREATE TRIGGER candidate_run_accept BEFORE UPDATE OF state ON candidates
WHEN NEW.state='accepted' AND NEW.run_id IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM current_ai_results WHERE id=NEW.run_id)
BEGIN SELECT RAISE(ABORT,'stale AI result'); END;
CREATE TABLE research_history (
 id INTEGER PRIMARY KEY, target INTEGER NOT NULL REFERENCES objects, field TEXT NOT NULL,
 provider TEXT NOT NULL REFERENCES source_profiles, query_hash BLOB NOT NULL CHECK(length(query_hash)=32),
 run_id INTEGER REFERENCES ai_runs, checked_ms INTEGER NOT NULL, next_ms INTEGER,
 result TEXT NOT NULL CHECK(result IN ('found','no_result','temporary_error','limited','budget','cancelled','blocked')),
 misses INTEGER NOT NULL DEFAULT 0 CHECK(misses>=0),
 CHECK(result<>'no_result' OR misses>0), CHECK(result<>'found' OR misses=0)
) STRICT;
CREATE INDEX research_lookup ON research_history(target,field,provider,checked_ms DESC);
CREATE INDEX research_due ON research_history(next_ms) WHERE next_ms IS NOT NULL;
CREATE TABLE job_deps (
 job_id INTEGER NOT NULL REFERENCES jobs, requires INTEGER NOT NULL REFERENCES jobs,
 on_failure TEXT NOT NULL DEFAULT 'block' CHECK(on_failure IN ('block','continue','cancel')),
 PRIMARY KEY(job_id,requires), CHECK(job_id<>requires)
) STRICT, WITHOUT ROWID;
CREATE INDEX dependent_jobs ON job_deps(requires);
CREATE TRIGGER dependency_cycle BEFORE INSERT ON job_deps
WHEN EXISTS(WITH RECURSIVE upstream(id) AS (
 SELECT NEW.requires UNION SELECT d.requires FROM job_deps d JOIN upstream u ON d.job_id=u.id)
 SELECT 1 FROM upstream WHERE id=NEW.job_id)
BEGIN SELECT RAISE(ABORT,'job dependency cycle'); END;
CREATE TRIGGER fixed_dependency BEFORE UPDATE ON job_deps
BEGIN SELECT RAISE(ABORT,'replace dependency'); END;
-- A GPU reservation coordinates our own requests only. It never controls Strata.
CREATE TABLE gpu_owner (
 slot INTEGER PRIMARY KEY CHECK(slot=1), owner TEXT NOT NULL CHECK(owner IN ('text','audio')),
 session_uuid BLOB NOT NULL CHECK(length(session_uuid)=16), generation INTEGER NOT NULL CHECK(generation>0),
 phase TEXT NOT NULL CHECK(phase IN ('preparing','ready','draining','recovering')), lease_until INTEGER NOT NULL
) STRICT;
CREATE TABLE job_attempts (
 job_id INTEGER NOT NULL REFERENCES jobs, generation INTEGER NOT NULL CHECK(generation>0),
 session_uuid BLOB NOT NULL CHECK(length(session_uuid)=16), worker TEXT NOT NULL,
 route_revision INTEGER NOT NULL CHECK(route_revision>0), input_hash BLOB NOT NULL CHECK(length(input_hash)=32),
 gpu_generation INTEGER, start_seq INTEGER REFERENCES decisions,
 started_ms INTEGER NOT NULL, heartbeat_ms INTEGER NOT NULL, lease_until INTEGER NOT NULL,
 finished_ms INTEGER, outcome TEXT CHECK(outcome IN ('completed','failed','paused','cancelled','stale','interrupted')),
 error_code TEXT, PRIMARY KEY(job_id,generation),
 CHECK(heartbeat_ms>=started_ms AND lease_until>heartbeat_ms AND finished_ms>=heartbeat_ms),
 CHECK((outcome IS NULL)=(finished_ms IS NULL))
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX active_worker ON job_attempts(job_id) WHERE outcome IS NULL;
CREATE UNIQUE INDEX active_gpu_worker ON job_attempts((1)) WHERE gpu_generation IS NOT NULL AND outcome IS NULL;
CREATE INDEX expired_workers ON job_attempts(lease_until) WHERE outcome IS NULL;
CREATE TRIGGER claim_job BEFORE INSERT ON job_attempts BEGIN
 SELECT CASE WHEN NEW.outcome IS NOT NULL OR NOT EXISTS(
   SELECT 1 FROM jobs j WHERE j.id=NEW.job_id AND j.state='pending'
   AND j.attempts+1=NEW.generation AND NEW.route_revision=j.route_revision
   AND (j.queue NOT IN ('local','audio') OR NEW.gpu_generation IS NOT NULL)
   AND (NEW.gpu_generation IS NULL OR EXISTS(SELECT 1 FROM gpu_owner g
      WHERE g.generation=NEW.gpu_generation AND g.session_uuid=NEW.session_uuid
      AND g.phase='ready' AND g.owner=CASE WHEN j.queue='audio' THEN 'audio' ELSE 'text' END
      AND g.lease_until>NEW.started_ms))
   AND ((j.queue<>'audio' AND NEW.start_seq IS NULL) OR (j.queue='audio' AND EXISTS(
      SELECT 1 FROM decisions d WHERE d.seq=NEW.start_seq AND d.actor='user' AND d.target=j.id
      AND d.action='start_audio' AND json_extract(d.change_json,'$.session')=hex(NEW.session_uuid)
      AND json_extract(d.change_json,'$.input')=hex(NEW.input_hash)
      AND NOT EXISTS(SELECT 1 FROM decisions u WHERE u.reverses=d.seq))))
   AND NOT EXISTS(SELECT 1 FROM job_deps d JOIN jobs p ON p.id=d.requires WHERE d.job_id=j.id
      AND p.state<>'completed' AND NOT (d.on_failure='continue' AND p.state IN ('failed','cancelled','stale')))
 ) THEN RAISE(ABORT,'job not ready or not authorized') END;
END;
CREATE TRIGGER start_attempt AFTER INSERT ON job_attempts BEGIN
 UPDATE jobs SET attempts=NEW.generation,state='running',wait_reason=NULL WHERE id=NEW.job_id;
END;
CREATE TRIGGER guard_running BEFORE UPDATE ON jobs
WHEN (NEW.state IN ('running','pausing'))<>EXISTS(SELECT 1 FROM job_attempts WHERE job_id=OLD.id AND outcome IS NULL)
 OR (NEW.state IN ('running','pausing') AND NOT EXISTS(SELECT 1 FROM job_attempts a
     WHERE a.job_id=NEW.id AND a.generation=NEW.attempts AND a.route_revision=NEW.route_revision AND a.outcome IS NULL))
BEGIN SELECT RAISE(ABORT,'worker claim required'); END;
CREATE TRIGGER attempt_history BEFORE UPDATE ON job_attempts
WHEN OLD.outcome IS NOT NULL OR OLD.job_id<>NEW.job_id OR OLD.generation<>NEW.generation
 OR OLD.session_uuid<>NEW.session_uuid OR OLD.worker<>NEW.worker OR OLD.started_ms<>NEW.started_ms
 OR OLD.input_hash<>NEW.input_hash OR OLD.route_revision<>NEW.route_revision
 OR OLD.start_seq IS NOT NEW.start_seq OR OLD.gpu_generation IS NOT NEW.gpu_generation
 OR NEW.heartbeat_ms<OLD.heartbeat_ms OR NEW.heartbeat_ms>=OLD.lease_until
 OR (NEW.outcome='completed' AND NEW.finished_ms>=OLD.lease_until)
BEGIN SELECT RAISE(ABORT,'closed or expired attempt'); END;
CREATE TABLE resource_leases (
 resource TEXT NOT NULL CHECK(length(trim(resource))>0), slot INTEGER NOT NULL CHECK(slot>0),
 job_id INTEGER NOT NULL, generation INTEGER NOT NULL, PRIMARY KEY(resource,slot),
 FOREIGN KEY(job_id,generation) REFERENCES job_attempts
) STRICT, WITHOUT ROWID;
CREATE INDEX leases_by_worker ON resource_leases(job_id,generation);
CREATE TRIGGER active_lease BEFORE INSERT ON resource_leases
WHEN NOT EXISTS(SELECT 1 FROM job_attempts WHERE job_id=NEW.job_id AND generation=NEW.generation AND outcome IS NULL)
BEGIN SELECT RAISE(ABORT,'inactive lease'); END;
CREATE TRIGGER fixed_lease BEFORE UPDATE ON resource_leases
BEGIN SELECT RAISE(ABORT,'release and reacquire'); END;
CREATE TRIGGER finish_attempt AFTER UPDATE OF outcome ON job_attempts WHEN NEW.outcome IS NOT NULL BEGIN
 DELETE FROM resource_leases WHERE job_id=NEW.job_id AND generation=NEW.generation;
 UPDATE jobs SET state=CASE WHEN NEW.outcome='interrupted' THEN 'recovering' ELSE NEW.outcome END,
   wait_reason=CASE WHEN NEW.outcome='paused' THEN coalesce(NEW.error_code,'paused') END,
   last_error=NEW.error_code WHERE id=NEW.job_id AND attempts=NEW.generation;
END;
CREATE TABLE job_checkpoints (
 job_id INTEGER NOT NULL, step TEXT NOT NULL, generation INTEGER NOT NULL,
 saved_ms INTEGER NOT NULL, data_json TEXT NOT NULL CHECK(json_valid(data_json) AND json_type(data_json)='object'),
 artifact_ref TEXT, artifact_hash BLOB CHECK(length(artifact_hash)=32),
 PRIMARY KEY(job_id,step), FOREIGN KEY(job_id,generation) REFERENCES job_attempts,
 CHECK((artifact_ref IS NULL)=(artifact_hash IS NULL))
) STRICT, WITHOUT ROWID;
CREATE VIEW live_attempts AS
 SELECT a.*,CASE WHEN a.gpu_generation IS NULL THEN a.lease_until
                 ELSE min(a.lease_until,g.lease_until) END AS valid_until
 FROM job_attempts a JOIN jobs j ON j.id=a.job_id AND j.attempts=a.generation
 LEFT JOIN gpu_owner g ON g.generation=a.gpu_generation AND g.session_uuid=a.session_uuid
 WHERE a.outcome IS NULL AND j.state IN ('running','pausing') AND a.route_revision=j.route_revision
 AND (a.start_seq IS NULL OR NOT EXISTS(SELECT 1 FROM decisions d WHERE d.reverses=a.start_seq))
 AND (a.gpu_generation IS NULL OR (g.phase IN ('ready','draining')
      AND g.owner=CASE WHEN j.queue='audio' THEN 'audio' ELSE 'text' END));
CREATE TRIGGER valid_completion BEFORE UPDATE OF outcome ON job_attempts
WHEN NEW.outcome='completed' AND NOT EXISTS(SELECT 1 FROM live_attempts a
 WHERE a.job_id=NEW.job_id AND a.generation=NEW.generation AND NEW.finished_ms<a.valid_until)
BEGIN SELECT RAISE(ABORT,'stale completion'); END;
CREATE TRIGGER checkpoint_insert BEFORE INSERT ON job_checkpoints
WHEN NOT EXISTS(SELECT 1 FROM live_attempts a WHERE a.job_id=NEW.job_id AND a.generation=NEW.generation
 AND NEW.saved_ms>=a.started_ms AND NEW.saved_ms<a.valid_until)
BEGIN SELECT RAISE(ABORT,'stale checkpoint'); END;
CREATE TRIGGER checkpoint_update BEFORE UPDATE ON job_checkpoints
WHEN OLD.job_id<>NEW.job_id OR OLD.step<>NEW.step OR OLD.saved_ms>NEW.saved_ms
 OR NOT EXISTS(SELECT 1 FROM live_attempts a WHERE a.job_id=NEW.job_id AND a.generation=NEW.generation
 AND NEW.saved_ms>=a.started_ms AND NEW.saved_ms<a.valid_until)
BEGIN SELECT RAISE(ABORT,'stale checkpoint'); END;
CREATE TABLE provider_limits (
 scope TEXT PRIMARY KEY CHECK(length(trim(scope))>0), max_parallel INTEGER NOT NULL CHECK(max_parallel>0),
 interval_ms INTEGER NOT NULL CHECK(interval_ms>=0), failures INTEGER NOT NULL DEFAULT 0 CHECK(failures>=0),
 next_ms INTEGER, cooldown_ms INTEGER, budget_json TEXT CHECK(json_valid(budget_json) AND json_type(budget_json)='object')
) STRICT, WITHOUT ROWID;
CREATE TABLE scheduler_events (
 id INTEGER PRIMARY KEY, session_uuid BLOB NOT NULL CHECK(length(session_uuid)=16),
 job_id INTEGER REFERENCES jobs, generation INTEGER, recorded_ms INTEGER NOT NULL,
 kind TEXT NOT NULL, detail_json TEXT NOT NULL CHECK(json_valid(detail_json) AND json_type(detail_json)='object'),
 CHECK(generation IS NULL OR job_id IS NOT NULL), FOREIGN KEY(job_id,generation) REFERENCES job_attempts
) STRICT;
CREATE INDEX events_by_job ON scheduler_events(job_id,recorded_ms);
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
-- Evaluate the same gates on approval, execution and commit. Never infer validation
-- from standard mode alone. NULL scores and missing competitors cannot pass automatically.
CREATE VIEW eligible_plans AS
SELECT p.id FROM plans p JOIN batches b ON b.id=p.batch_id
JOIN releases r ON r.id=p.release_id
JOIN match_assessments a ON a.plan_id=p.id AND a.release_id=r.id
 AND a.snapshot_hash=p.snapshot_hash AND a.identity_status=r.identity_status
WHERE b.mode IN ('conservative','standard') AND r.identity_status<>'provisional'
 AND NOT EXISTS(SELECT 1 FROM pending_review h WHERE h.target=p.id)
 AND (p.state NOT IN ('executing','committed') OR EXISTS(
   SELECT 1 FROM archive_run_items x JOIN archive_runs ar ON ar.id=x.run_id
   WHERE x.plan_id=p.id AND ar.batch_id=p.batch_id AND ar.sealed_ms IS NOT NULL
   AND x.snapshot_hash=p.snapshot_hash AND x.approval_seq IS p.approval_seq
   AND x.validation_seq IS p.validation_seq))
 AND (p.copy_id IS NULL OR EXISTS(SELECT 1 FROM copies c WHERE c.id=p.copy_id
      AND c.library_id=p.target_library AND c.release_id=r.id))
 AND p.risk IN ('green','yellow') AND a.grouping_ok=1 AND a.tracks_ok=1
 AND json_array_length(a.blockers)=0
 AND NOT EXISTS(SELECT 1 FROM track_matches m WHERE m.plan_id=p.id AND m.state IN ('extra','ambiguous'))
 AND (
   EXISTS(SELECT 1 FROM decisions d WHERE d.seq=p.approval_seq AND d.target=p.id
      AND d.actor='user' AND d.action=CASE r.identity_status
         WHEN 'unresolved' THEN 'accept_unresolved' ELSE 'approve_plan' END
      AND json_extract(d.change_json,'$.snapshot')=hex(p.snapshot_hash)
      AND NOT EXISTS(SELECT 1 FROM decisions undo WHERE undo.reverses=d.seq))
   OR (p.approval_seq IS NULL AND b.mode='standard' AND p.risk='green'
      AND NOT EXISTS(SELECT 1 FROM plan_inputs pi JOIN inputs i ON i.id=pi.input_id
          JOIN inboxes ib ON ib.id=i.inbox_id WHERE pi.plan_id=p.id
          AND (i.batch_id<>p.batch_id OR ib.import_mode='conservative'))
      AND a.album_score>=0.95 AND a.coverage>=0.65 AND a.margin>=0.10
      AND EXISTS(SELECT 1 FROM match_evidence e JOIN candidates k ON k.id=e.candidate_id
         JOIN candidate_evidence ce ON ce.candidate_id=k.id AND ce.evidence_id=e.evidence_id
         JOIN evidence ev ON ev.id=ce.evidence_id
         WHERE e.plan_id=p.id AND e.layer='album' AND ce.verdict='support'
           AND ev.verification='verified' AND ce.directness='direct' AND ev.grade<>'E'
           AND k.target=p.id AND k.state='accepted' AND (k.run_id IS NULL OR
             (k.claim_state='supported' AND k.run_id IN (SELECT id FROM current_ai_results))))
      AND EXISTS(SELECT 1 FROM track_matches m WHERE m.plan_id=p.id AND m.state='matched')
      AND NOT EXISTS(SELECT 1 FROM track_matches m WHERE m.plan_id=p.id AND m.state='missing')
      AND NOT EXISTS(SELECT 1 FROM tracks t WHERE t.release_id=r.id
         AND NOT EXISTS(SELECT 1 FROM track_matches m WHERE m.plan_id=p.id AND m.track_id=t.id))
      AND (r.identity_status='confirmed' OR EXISTS(
        SELECT 1 FROM decisions v WHERE v.seq=p.validation_seq AND v.target=p.target_library
          AND v.actor='user' AND v.action='enable_unresolved_auto' AND v.field=a.profile
          AND json_extract(v.change_json,'$.algorithm')=a.algorithm
          AND json_extract(v.change_json,'$.validated')=1
          AND NOT EXISTS(SELECT 1 FROM decisions d WHERE d.reverses=v.seq OR
            (d.target=v.target AND d.field=v.field AND d.seq>v.seq AND d.actor='user'
             AND d.action IN ('enable_unresolved_auto','disable_unresolved_auto')))
      ))
   )
 );
CREATE TRIGGER check_plans_INSERT BEFORE INSERT ON plans
WHEN NEW.state IN ('approved','executing','committed')
BEGIN SELECT RAISE(ABORT,'draft and assessment required'); END;
CREATE TRIGGER archive_order BEFORE UPDATE OF state ON plans
WHEN (NEW.state='executing' AND OLD.state<>'approved')
 OR (NEW.state='committed' AND OLD.state<>'executing')
 OR (OLD.state='committed' AND NEW.state<>'committed')
 OR (OLD.state='executing' AND NEW.state NOT IN ('committed','failed','stale','cancelled'))
BEGIN SELECT RAISE(ABORT,'invalid archive transition'); END;
CREATE TRIGGER frozen_selection BEFORE UPDATE ON plans
WHEN EXISTS(SELECT 1 FROM archive_run_items WHERE plan_id=OLD.id)
 AND (NEW.batch_id<>OLD.batch_id OR NEW.snapshot_hash<>OLD.snapshot_hash
 OR NEW.target_library<>OLD.target_library OR NEW.target_dir<>OLD.target_dir
 OR NEW.release_id IS NOT OLD.release_id OR NEW.risk<>OLD.risk OR NEW.summary_json<>OLD.summary_json
 OR NEW.approval_seq IS NOT OLD.approval_seq OR NEW.validation_seq IS NOT OLD.validation_seq
 OR (NEW.copy_id IS NOT OLD.copy_id AND NOT (OLD.copy_id IS NULL AND NEW.state='committed'))
 OR NEW.state='draft')
BEGIN SELECT RAISE(ABORT,'frozen selection'); END;
CREATE TRIGGER check_plans_UPDATE AFTER UPDATE ON plans
WHEN NEW.state IN ('approved','executing','committed') AND NOT EXISTS(
 SELECT 1 FROM eligible_plans WHERE id=NEW.id)
BEGIN SELECT RAISE(ABORT,'batch not authorized'); END;

CREATE TRIGGER disc_edition_insert BEFORE INSERT ON media
WHEN NEW.catalog_no IS NOT NULL AND (SELECT identity_status FROM releases WHERE id=NEW.release_id)<>'confirmed'
BEGIN SELECT RAISE(ABORT,'unverified disc catalog'); END;
CREATE TRIGGER disc_edition_update BEFORE UPDATE ON media
WHEN NEW.catalog_no IS NOT NULL AND (SELECT identity_status FROM releases WHERE id=NEW.release_id)<>'confirmed'
BEGIN SELECT RAISE(ABORT,'unverified disc catalog'); END;
CREATE TRIGGER art_scope_insert BEFORE INSERT ON artworks
WHEN NEW.status='approved' AND NEW.scope NOT IN ('shared','existing') AND EXISTS(
 SELECT 1 FROM copies c JOIN releases r ON r.id=c.release_id
 WHERE c.id=NEW.copy_id AND r.identity_status<>'confirmed')
BEGIN SELECT RAISE(ABORT,'unverified artwork'); END;
CREATE TRIGGER art_scope_update BEFORE UPDATE ON artworks
WHEN NEW.status='approved' AND NEW.scope NOT IN ('shared','existing') AND EXISTS(
 SELECT 1 FROM copies c JOIN releases r ON r.id=c.release_id
 WHERE c.id=NEW.copy_id AND r.identity_status<>'confirmed')
BEGIN SELECT RAISE(ABORT,'unverified artwork'); END;
CREATE TRIGGER release_scope BEFORE UPDATE OF identity_status ON releases
WHEN NEW.identity_status<>'confirmed' AND (
 EXISTS(SELECT 1 FROM media WHERE release_id=NEW.id AND catalog_no IS NOT NULL)
 OR EXISTS(SELECT 1 FROM artworks a JOIN copies c ON c.id=a.copy_id
           WHERE c.release_id=NEW.id AND a.status='approved' AND a.scope NOT IN ('shared','existing')))
BEGIN SELECT RAISE(ABORT,'review edition metadata first'); END;
CREATE TRIGGER copy_scope BEFORE UPDATE OF release_id ON copies
WHEN (SELECT identity_status FROM releases WHERE id=NEW.release_id)<>'confirmed' AND EXISTS(
 SELECT 1 FROM artworks WHERE copy_id=NEW.id AND status='approved' AND scope NOT IN ('shared','existing'))
BEGIN SELECT RAISE(ABORT,'review edition artwork first'); END;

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
-- Library maintenance. Preferences never change the physical collection.
CREATE TABLE copy_preferences (
 id INTEGER PRIMARY KEY, release_id INTEGER NOT NULL, copy_id INTEGER NOT NULL, track_id INTEGER,
 decision_seq INTEGER NOT NULL REFERENCES decisions,
 FOREIGN KEY(copy_id,release_id) REFERENCES copies(id,release_id),
 FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 UNIQUE(release_id,track_id)
) STRICT;
CREATE UNIQUE INDEX album_preference ON copy_preferences(release_id) WHERE track_id IS NULL;
CREATE TABLE copy_relations (
 old_copy INTEGER NOT NULL REFERENCES copies, new_copy INTEGER NOT NULL REFERENCES copies,
 relation TEXT NOT NULL CHECK(relation IN ('alternative','upgrade','replacement')),
 mastering TEXT NOT NULL DEFAULT 'unknown' CHECK(mastering IN ('unknown','same','different','suspected_same')),
 status TEXT NOT NULL CHECK(status IN ('candidate','confirmed','rejected')),
 evidence_json TEXT NOT NULL CHECK(json_valid(evidence_json)), decision_seq INTEGER REFERENCES decisions,
 PRIMARY KEY(old_copy,new_copy), CHECK(old_copy<>new_copy),
 CHECK(relation<>'replacement' OR status<>'confirmed' OR decision_seq IS NOT NULL)
) STRICT, WITHOUT ROWID;
CREATE TABLE file_overrides (
 file_id INTEGER NOT NULL REFERENCES audio(file_id), field TEXT NOT NULL COLLATE NOCASE,
 values_json TEXT NOT NULL CHECK(json_valid(values_json) AND json_type(values_json)='array'),
 decision_seq INTEGER NOT NULL REFERENCES decisions, changed_ms INTEGER NOT NULL,
 PRIMARY KEY(file_id,field), CHECK(length(trim(field))>0)
) STRICT, WITHOUT ROWID;
-- Snapshot revisions reference the last agreed values, not unreviewed observations.
CREATE TABLE external_changes (
 id INTEGER PRIMARY KEY, uuid BLOB NOT NULL UNIQUE CHECK(length(uuid)=16),
 copy_id INTEGER NOT NULL REFERENCES copies, file_id INTEGER, base_revision INTEGER,
 db_revision INTEGER NOT NULL CHECK(db_revision>0), detected_ms INTEGER NOT NULL,
 kind TEXT NOT NULL CHECK(kind IN ('tags','move','missing','content','lrc','cover','sidecar','unknown')),
 observed_hash BLOB CHECK(length(observed_hash)=32),
 audio_check TEXT NOT NULL DEFAULT 'unknown' CHECK(audio_check IN ('same','different','unknown','n/a')),
 diff_json TEXT NOT NULL CHECK(json_valid(diff_json)),
 state TEXT NOT NULL CHECK(state IN ('pending','conflict','accepted','restored','deferred','superseded')),
 decision_seq INTEGER REFERENCES decisions,
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id),
 FOREIGN KEY(file_id,base_revision) REFERENCES tag_snapshots(file_id,revision),
 CHECK(base_revision IS NULL OR file_id IS NOT NULL),
 CHECK(kind<>'tags' OR file_id IS NOT NULL),
 CHECK(kind<>'tags' OR state<>'accepted' OR
       (audio_check='same' AND observed_hash IS NOT NULL AND (base_revision IS NOT NULL OR decision_seq IS NOT NULL))),
 CHECK(state<>'accepted' OR kind NOT IN ('content','missing','unknown','sidecar') OR decision_seq IS NOT NULL)
) STRICT;
CREATE INDEX pending_external ON external_changes(copy_id,file_id) WHERE state IN ('pending','conflict','deferred');

-- A fill is one never-collected slot. Several slots can share a batch.
CREATE TABLE maintenance_plans (
 id INTEGER PRIMARY KEY REFERENCES objects, batch_id INTEGER NOT NULL REFERENCES batches,
 copy_id INTEGER NOT NULL, release_id INTEGER NOT NULL, track_id INTEGER, input_id INTEGER REFERENCES inputs,
 action TEXT NOT NULL CHECK(action IN ('fill','replace','retire','rearchive','retag','cover','lyrics','restore')),
 snapshot_hash BLOB NOT NULL CHECK(length(snapshot_hash)=32),
 scope_json TEXT NOT NULL CHECK(json_valid(scope_json) AND json_type(scope_json)='object'),
 blocked INTEGER NOT NULL DEFAULT 1 CHECK(blocked IN (0,1)),
 match_result TEXT CHECK(match_result IN ('same_spec','mixed','uncertain')),
 overlap INTEGER NOT NULL DEFAULT 1 CHECK(overlap IN (0,1)),
 approval_seq INTEGER REFERENCES decisions, backup_id INTEGER UNIQUE REFERENCES backups,
 state TEXT NOT NULL CHECK(state IN ('draft','approved','executing','committed','cancelled','failed','stale')),
 FOREIGN KEY(copy_id,release_id) REFERENCES copies(id,release_id),
 FOREIGN KEY(track_id,release_id) REFERENCES tracks(id,release_id),
 CHECK(action<>'fill' OR (track_id IS NOT NULL AND input_id IS NOT NULL AND match_result IS NOT NULL))
) STRICT;
CREATE INDEX maintenance_queue ON maintenance_plans(batch_id,state);
CREATE UNIQUE INDEX fill_slot ON maintenance_plans(copy_id,track_id)
 WHERE action='fill' AND state IN ('approved','executing');
CREATE TABLE track_provenance (
 copy_id INTEGER NOT NULL, track_id INTEGER NOT NULL, revision INTEGER NOT NULL CHECK(revision>0),
 file_id INTEGER NOT NULL, input_id INTEGER REFERENCES inputs, maintenance_id INTEGER REFERENCES maintenance_plans,
 source TEXT NOT NULL, event TEXT NOT NULL CHECK(event IN ('import','fill','replace','restore')),
 source_hash BLOB CHECK(length(source_hash)=32), recorded_ms INTEGER NOT NULL,
 PRIMARY KEY(copy_id,track_id,revision), FOREIGN KEY(copy_id,track_id) REFERENCES copy_tracks,
 FOREIGN KEY(file_id,copy_id) REFERENCES files(id,copy_id),
 CHECK(event='import' OR maintenance_id IS NOT NULL)
) STRICT, WITHOUT ROWID;
CREATE TRIGGER new_maintenance BEFORE INSERT ON maintenance_plans
WHEN NEW.state<>'draft' OR (SELECT kind FROM objects WHERE id=NEW.id) IS NOT 'maintenance'
BEGIN SELECT RAISE(ABORT,'maintenance draft required'); END;
CREATE TRIGGER fixed_maintenance BEFORE UPDATE OF id,batch_id,copy_id,release_id,track_id,input_id,
 action,snapshot_hash,scope_json,match_result,overlap ON maintenance_plans
BEGIN SELECT RAISE(ABORT,'create a new maintenance draft'); END;
CREATE TRIGGER maintenance_steps BEFORE UPDATE OF state ON maintenance_plans
WHEN NOT ((OLD.state='draft' AND NEW.state='approved') OR
 (OLD.state='approved' AND NEW.state='executing') OR (OLD.state='executing' AND NEW.state='committed')
 OR (OLD.state IN ('draft','approved','executing') AND NEW.state IN ('cancelled','failed','stale')))
BEGIN SELECT RAISE(ABORT,'invalid maintenance transition'); END;
CREATE TRIGGER maintenance_gate BEFORE UPDATE ON maintenance_plans
WHEN NEW.state IN ('approved','executing','committed') BEGIN
 SELECT CASE WHEN NEW.blocked=1 OR NOT EXISTS(
  SELECT 1 FROM batches b JOIN releases r ON r.id=NEW.release_id
  WHERE b.id=NEW.batch_id AND b.mode IN ('conservative','standard')
  AND NOT EXISTS(SELECT 1 FROM pending_review h WHERE h.target=NEW.id)
  AND (NEW.input_id IS NULL OR EXISTS(SELECT 1 FROM inputs i WHERE i.id=NEW.input_id AND i.batch_id=b.id))
  AND ((NEW.approval_seq IS NULL AND b.mode='standard' AND NEW.action='fill'
        AND NOT EXISTS(SELECT 1 FROM inputs i JOIN inboxes ib ON ib.id=i.inbox_id
          WHERE i.id=NEW.input_id AND ib.import_mode='conservative')
        AND NEW.match_result='same_spec' AND NEW.overlap=0 AND r.identity_status='confirmed'
        AND json_extract(NEW.scope_json,'$.verified_match')=1
        AND NOT EXISTS(SELECT 1 FROM external_changes x WHERE x.copy_id=NEW.copy_id
            AND x.state IN ('pending','conflict','deferred') AND x.kind IN ('missing','content','move','unknown')))
   OR EXISTS(SELECT 1 FROM decisions d WHERE d.seq=NEW.approval_seq AND d.target=NEW.id
        AND d.actor='user' AND d.action='approve_maintenance'
        AND json_extract(d.change_json,'$.snapshot')=hex(NEW.snapshot_hash)
        AND NOT EXISTS(SELECT 1 FROM decisions u WHERE u.reverses=d.seq))))
 THEN RAISE(ABORT,'maintenance not authorized') END;
 SELECT CASE WHEN NEW.action='fill' AND NEW.state<>'committed' AND EXISTS(
  SELECT 1 FROM copy_tracks WHERE copy_id=NEW.copy_id AND track_id=NEW.track_id)
 THEN RAISE(ABORT,'slot already collected') END;
 SELECT CASE WHEN NEW.action='fill' AND NEW.state='committed' AND NOT EXISTS(
  SELECT 1 FROM track_provenance p JOIN copy_tracks ct USING(copy_id,track_id,file_id)
  WHERE p.maintenance_id=NEW.id AND p.copy_id=NEW.copy_id AND p.track_id=NEW.track_id
   AND p.input_id=NEW.input_id AND p.event='fill')
 THEN RAISE(ABORT,'missing fill provenance') END;
 SELECT CASE WHEN NEW.action IN ('replace','retire') AND NEW.state='committed' AND NOT EXISTS(
  SELECT 1 FROM backups b WHERE b.id=NEW.backup_id AND b.batch_id=NEW.batch_id AND b.kind='original'
  AND b.verified_ms IS NOT NULL AND b.state='verified' AND b.cleared_seq IS NULL
  AND b.remind_ms>=b.verified_ms+2592000000)
 THEN RAISE(ABORT,'verified original backup required') END;
END;
PRAGMA user_version=7;
COMMIT;
