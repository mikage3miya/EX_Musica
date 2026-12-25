"""Synthetic size model. Creates only temporary databases."""
import argparse
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile

HERE = Path(__file__).resolve().parent


def schema(db, name):
    db.executescript((HERE / f"{name}.sql").read_text(encoding="utf-8"))


def report(db, title):
    db.commit()
    assert db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0] == 0
    size = db.execute("PRAGMA page_size").fetchone()[0]
    pages = db.execute("PRAGMA page_count").fetchone()[0]
    print(f"{title:26} {pages * size / 1048576:8.2f} MiB", flush=True)


def measure(db, n, cache):
    schema(db, "cache" if cache else "core")
    q = db.execute
    a = (n * 3 + 49) // 50
    # Blocks of synthetic keys are only for the benchmark.
    q("CREATE TEMP TABLE seq(i INTEGER PRIMARY KEY, album INTEGER, pos INTEGER)")
    q("""WITH RECURSIVE series(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM series WHERE i<?)
        INSERT INTO seq SELECT i, 1+(i-1)*?/?,
        1+(i-1)-(((i-1)*?/?)*?+?-1)/? FROM series""", (n,a,n,a,n,n,a,a))
    if cache:
        q("""INSERT INTO search_docs SELECT i,randomblob(16),1,
          '星の音楽集 '||album||' 第'||pos||'曲 空を見上げて '||i||
          ' 星野ユイ 佐藤ミカ 星空の物語 オープニングテーマ 主題歌' FROM seq""")
        report(db, "normalized metadata")
        q("INSERT INTO search_fts(search_fts) VALUES('rebuild')")
        report(db, "+ FTS5 trigram")
        q("INSERT INTO fingerprints SELECT randomblob(32),'demo',zeroblob(1024) FROM seq")
        report(db, "+ fingerprints")
        q("INSERT INTO responses SELECT randomblob(32),'demo',1,2,'demo',zeroblob(8192) FROM seq WHERE i<=?", (a,))
        report(db, "+ responses")
        return

    def add(kind, block, sql, count=n):
        base = block * n
        q("""INSERT INTO objects(id,uuid,kind,created_ms)
          SELECT ?+i,randomblob(16),?,1800000000000 FROM seq WHERE i<=?""",
          (base, kind, count))
        q(sql.replace("@", str(base)+"+i").replace("#", str(n)) + " FROM seq WHERE i<=?", (count,))

    add("library",0,"INSERT INTO libraries(id,name) SELECT @,'音楽'",1)
    add("release_group",1,"INSERT INTO release_groups SELECT @,'星の音楽集 '||i,'2025-01-01'",a)
    add("release",2,"""INSERT INTO releases(id,group_id,title,album_artist,release_date,catalog_no,expected_discs,identity_status)
        SELECT @,#+i,'星の音楽集 '||i,'星野ユイ','2025-01-01','EX-'||i,1,'confirmed'""",a)
    q("INSERT INTO media SELECT 2*?+album,1,NULL,NULL,count(*) FROM seq GROUP BY album",(n,))
    add("copy",3,"""INSERT INTO copies(id,library_id,release_id,rel_dir,path_key,spec)
        SELECT @,1,2*#+i,'2025/01/[20250101] 星野ユイ - 星の音楽集 '||i,
        '2025/01/[20250101] 星野ユイ - 星の音楽集 '||i,'FLAC 16-44.1'""",a)
    add("entity",4,"INSERT INTO entities SELECT @,'person','佐藤ミカ '||i,NULL",a)
    add("song",5,"INSERT INTO songs SELECT @,'空を見上げて '||i,NULL")
    add("recording",6,"INSERT INTO recordings SELECT @,5*#+i,NULL,200000,NULL,'vocals'")
    add("track",7,"INSERT INTO tracks SELECT @,2*#+album,1,pos,6*#+i,'空を見上げて '||i,'星野ユイ',200000")
    add("file",8,"""INSERT INTO files(id,copy_id,rel_path,path_key,kind,bytes,mtime_ms,sha256)
        SELECT @,3*#+album,pos||' - 空を見上げて.flac',pos||' - 空を見上げて.flac',
        'audio',25600000,1800000000000,randomblob(32)""")
    q("""INSERT INTO audio(file_id,codec,sample_rate,bits,channels,sample_count,pcm_hash,hash_profile)
        SELECT id,'FLAC',44100,16,2,8820000,randomblob(32),'PCM1' FROM files""")
    q("""INSERT INTO copy_tracks(copy_id,track_id,release_id,file_id,end_sample)
        SELECT 3*?+album,7*?+i,2*?+album,8*?+i,8820000 FROM seq""",(n,)*4)
    for block, target, role in [(9,7,"artist"),(10,6,"vocal"),(11,5,"composer")]:
        add("credit",block,f"""INSERT INTO credits SELECT @,{target}*#+i,4*#+album,
            '{role}',0,'佐藤ミカ '||album,NULL,'confirmed'""")
    add("work",12,"INSERT INTO works SELECT @,'星空の物語 '||i,'animation',NULL",a)
    add("usage",13,"INSERT INTO work_usages SELECT @,6*#+i,12*#+album,'OP',1,NULL,'confirmed'",n//5)
    q("""INSERT INTO tag_snapshots SELECT id,1,json_object('TITLE',rel_path,'ALBUM','星の音楽集',
        'ARTIST','星野ユイ','COMMENT',hex(zeroblob(120))),1800000000000 FROM files""")
    for field in ("title","artist"):
        q("INSERT INTO field_state SELECT id,?,NULL,NULL,'auto',0,1800000000000 FROM tracks",(field,))
    q("""INSERT INTO decisions(uuid,target,action,change_json,actor,created_ms)
       SELECT randomblob(16),id,'accept',json_object('after',title),'user',1800000000000 FROM tracks LIMIT ?""",(n//10,))
    report(db, "catalog + tags + review")
    v = n*3//5
    add("file",14,"""INSERT INTO files(id,copy_id,rel_path,path_key,kind,bytes,sha256)
        SELECT @,3*#+album,pos||' - 空を見上げて.lrc',pos||' - 空を見上げて.lrc',
        'lrc',3200,randomblob(32)""",v)
    q("""INSERT INTO track_lrc(copy_id,track_id,lrc_file_id,origin,text_state,timing_state)
        SELECT 3*?+album,7*?+i,14*?+i,'web','human','auto'
        FROM seq WHERE i<=?""",(n,n,n,v))
    report(db, "+ external LRC metadata")
    add("batch",15,"""INSERT INTO batches(id,mode,name,origin,state,created_ms)
        SELECT @,'conservative','初回整理','history','open',1800000000000""",1)
    q("INSERT INTO inboxes(id,uuid,root,watch) VALUES(1,randomblob(16),'Inbox',1)")
    q("""INSERT INTO inputs(id,batch_id,inbox_id,path_key,rel_path,bytes,mtime_ms,sha256,state,original_metadata)
        SELECT i,15*?+1,1,album||'/'||pos,album||'/'||pos||'.flac',25600000,1800000000000,
               randomblob(32),'ready',json_object('title','空を見上げて '||i) FROM seq""",(n,))
    add("plan",16,"""INSERT INTO plans(id,batch_id,target_library,target_dir,snapshot_hash,risk,state,summary_json,release_id)
        SELECT @,15*#+1,1,'2025/01/'||i,randomblob(32),'green','draft','{}',2*#+i""",a)
    q("INSERT INTO plan_inputs SELECT 16*?+album,i FROM seq",(n,))
    q("""INSERT INTO match_assessments(plan_id,release_id,snapshot_hash,profile,algorithm,album_score,
        coverage,runner_up,identity_status,grouping_ok,tracks_ok,blockers,factors)
        SELECT id,release_id,snapshot_hash,'commercial','v1',0.98,0.85,0.5,'confirmed',1,1,'[]',
               json_object('titles',1,'duration',0.95) FROM plans""")
    q("""INSERT INTO track_matches SELECT 16*?+album,pos,2*?+album,i,0,7*?+i,0.99,0,'matched'
        FROM seq""",(n,n,n))
    q("INSERT INTO release_events SELECT id,0,'physical',release_date,NULL,'JP',NULL FROM releases")
    for j in range(3):
        add("candidate",17+j,f"""INSERT INTO candidates(id,target,domain,payload,state)
            SELECT @,16*#+i,'album',json_object('title','星の音楽集 '||i,'rank',{j+1}),'new'""",a)
        q("""INSERT INTO evidence(id,uuid,input_id,field,scope,locator,method,observed_ms,content_hash,
            grade,upstream_key,summary,verification)
            SELECT ?+i,randomblob(16),(SELECT min(input_id) FROM plan_inputs WHERE plan_id=16*?+i),
            'title','album','ALBUM','tag',1800000000000,randomblob(32),'D','file:'||i,
            '星の音楽集 '||i,'pending' FROM seq WHERE i<=?""",(j*a,n,a))
        q("""INSERT INTO candidate_evidence SELECT ?+i,?+i,'direct','support',1
            FROM seq WHERE i<=?""",((17+j)*n,j*a,a))
        q("""INSERT INTO match_evidence SELECT 16*?+i,?,?+i,?+i,'album'
            FROM seq WHERE i<=?""",(n,j,(17+j)*n,j*a,a))
    report(db, "+ recognition and inputs")
    q("INSERT INTO source_profiles VALUES('demo','official','A',1)")
    q("""INSERT INTO ai_providers(id,uuid,mode,adapter,config_ref,model,enabled)
        VALUES(1,randomblob(16),'local','strata','demo','demo',1)""")
    add("job",20,"""INSERT INTO jobs(id,batch_id,target,queue,provider_id,task,state,dedup_key,payload)
        SELECT @,15*#+1,16*#+i,'local',1,'compare_candidates','pending','demo-'||i,'{}'""",a)
    q("""INSERT INTO ai_runs(id,uuid,job_id,provider_id,mode,route_revision,attempt,stage,model_id,
        prompt_version,policy_version,input_hash,exposure,state,started_ms,finished_ms)
        SELECT i,randomblob(16),20*?+i,1,'local',1,1,'primary','demo','v1','v1',randomblob(32),
        'local','completed',1800000000000+(i-1)*1000,1800000000000+i*1000 FROM seq WHERE i<=?""",(n,a))
    q("""INSERT INTO research_history(target,field,provider,query_hash,run_id,checked_ms,result)
        SELECT 16*?+i,'title','demo',randomblob(32),i,1800000000000+i*1000,'found' FROM seq WHERE i<=?""",(n,a))
    report(db, "+ AI and research history")
    q("""INSERT INTO track_provenance(copy_id,track_id,revision,file_id,input_id,source,event,source_hash,recorded_ms)
        SELECT 3*?+album,7*?+i,1,8*?+i,i,'Inbox','import',sha256,1800000000000
        FROM seq JOIN inputs ON inputs.id=seq.i""",(n,n,n))
    q("""INSERT INTO external_changes(uuid,copy_id,file_id,base_revision,db_revision,detected_ms,
        kind,observed_hash,audio_check,diff_json,state)
        SELECT randomblob(16),3*?+album,8*?+i,1,1,1800000010000,'tags',randomblob(32),'same',
        json_object('field','TITLE','observed','空を見上げて '||i),'pending'
        FROM seq WHERE i<=?""",(n,n,n//20))
    report(db, "+ track history and changes")
    q("""INSERT INTO search_aliases SELECT 2*?+i,'別名'||i,'別名'||i,1800000000000
        FROM seq WHERE i<=?""",(n,a))
    add("quality_profile",21,"""INSERT INTO quality_profiles
        SELECT @,'均衡','balanced',1,'{}'""",1)
    add("playlist",22,"""INSERT INTO playlists(id,name,kind,query_version,query_json,profile_id,
        scenario,dedup,selection_scope,result_revision,refreshed_ms)
        SELECT @,'選曲 '||i,'smart',1,'{"where":{"all":[]},"limit":100}',21*#+1,
        'general','recording','library',1,1800000000000""",(n+99)//100)
    q("""INSERT INTO playlist_dependencies(playlist_id,topic)
        SELECT id,'catalog' FROM playlists""")
    q("""INSERT INTO playlist_items(playlist_id,list_kind,position,copy_id,track_id,file_id)
        SELECT 22*?+1+(i-1)/100,'last_result',(i-1)%100,3*?+album,7*?+i,8*?+i
        FROM seq""",(n,)*4)
    report(db, "+ aliases and playlists")
    q("""INSERT INTO quality_assessments(copy_id,track_id,file_id,pcm_hash,hash_profile,
        start_sample,end_sample,source_quality,upsampling,effective_bits,basis_json,assessed_ms)
        SELECT copy_id,track_id,file_id,pcm_hash,hash_profile,start_sample,end_sample,
        'unknown','suspected',NULL,'{"method":"demo","version":1}',1800000000000
        FROM copy_tracks JOIN audio USING(file_id) WHERE track_id%10=0""")
    report(db, "+ quality assessments")
    q("""INSERT INTO review_edits
        SELECT id,1,1,randomblob(16),'edit','[{"field":"event_name","op":"fill","value":"C105"}]',
        1800000000000 FROM plans""")
    q("""INSERT INTO review_holds(target,note,wake_on,created_ms)
        SELECT id,'確認待ち','evidence',1800000000000 FROM plans WHERE id%10=0""")
    q("""INSERT INTO ui_workspaces
        SELECT 'main','main',id,NULL,1,1,'{"filter":"open"}',1800000000000 FROM batches""")
    # Leave every tenth album on hold. Seal only approved subsets of up to 100.
    q("""INSERT INTO review_edits
        SELECT id,2,1,randomblob(16),'discard','[]',1800000000001 FROM plans WHERE id%10<>0""")
    q("""INSERT INTO decisions(uuid,target,action,change_json,actor,created_ms)
        SELECT randomblob(16),id,'approve_plan',json_object('snapshot',hex(snapshot_hash)),
        'user',1800000000002 FROM plans WHERE id%10<>0""")
    q("""UPDATE plans SET state='approved',approval_seq=(SELECT seq FROM decisions d
        WHERE d.target=plans.id AND d.action='approve_plan') WHERE id%10<>0""")
    approved = q("SELECT id,batch_id,snapshot_hash,approval_seq FROM plans WHERE state='approved' ORDER BY id").fetchall()
    for start in range(0,len(approved),100):
        part = approved[start:start+100]
        run = q("""INSERT INTO archive_runs(uuid,batch_id,item_count,created_ms)
            VALUES(randomblob(16),?,?,1800000000003)""",(part[0][1],len(part))).lastrowid
        db.executemany("INSERT INTO archive_run_items VALUES(?,?,?,?,?,NULL)",
                       [(run,p,i,h,d) for i,(p,_,h,d) in enumerate(part)])
        q("UPDATE archive_runs SET sealed_ms=1800000000004 WHERE id=?",(run,))
    assert q("SELECT count(*) FROM archive_run_items").fetchone()[0]==len(approved)
    report(db, "+ review and submissions")
    q("INSERT INTO gpu_owner VALUES(1,'text',zeroblob(16),1,'ready',1801000000000)")
    q("INSERT INTO provider_limits(scope,max_parallel,interval_ms) VALUES('source:demo',1,1000)")
    for job_id,started,ended,digest in q("SELECT job_id,started_ms,finished_ms,input_hash FROM ai_runs").fetchall():
        q("""INSERT INTO job_attempts(job_id,generation,session_uuid,worker,route_revision,
            input_hash,gpu_generation,started_ms,heartbeat_ms,lease_until)
            VALUES(?,1,zeroblob(16),'worker-1',1,?,1,?,?,?)""",(job_id,digest,started,started,ended+30000))
        q("""INSERT INTO job_checkpoints(job_id,step,generation,saved_ms,data_json)
            VALUES(?,'compare',1,?,'{"schema":1,"candidates":3}')""",(job_id,ended))
        q("UPDATE job_attempts SET finished_ms=?,outcome='completed' WHERE job_id=?",(ended,job_id))
    q("DELETE FROM gpu_owner")
    q("""INSERT INTO scheduler_events(session_uuid,job_id,generation,recorded_ms,kind,detail_json)
        SELECT session_uuid,job_id,generation,finished_ms,'recovered','{}'
        FROM job_attempts WHERE job_id%10=0""")
    report(db, "+ scheduler history")
    if q("PRAGMA foreign_key_check").fetchone() or q("PRAGMA integrity_check").fetchone()!=("ok",):
        raise RuntimeError("integrity check failed")
    # Measure named secondary indexes only. Never change the original test database.
    indexes = q("SELECT name FROM sqlite_schema WHERE type='index' AND sql IS NOT NULL").fetchall()
    with closing(sqlite3.connect(":memory:")) as scratch:
        db.backup(scratch)
        def used():
            return sum(scratch.execute(f"PRAGMA {p}").fetchone()[0]*s for p,s in
                       (("page_count",1),("freelist_count",-1))) * scratch.execute("PRAGMA page_size").fetchone()[0]
        before = used()
        for (name,) in indexes:
            scratch.execute(f'DROP INDEX "{name}"')
        print(f"  incl. explicit indexes   {(before-used())/1048576:8.2f} MiB",flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("tracks", type=int, nargs="?", default=50000)
    n = parser.parse_args().tracks
    if n < 10:
        parser.error("use at least 10 tracks")
    print("SQLite",sqlite3.sqlite_version,"tracks",n,"albums",(n*3+49)//50)
    with tempfile.TemporaryDirectory() as folder:
        for cache in (False, True):
            with closing(sqlite3.connect(Path(folder)/("cache.db" if cache else "musica.db"))) as db:
                measure(db,n,cache)
