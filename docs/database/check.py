"""Run the design's constraint examples in RAM. No user databases are opened."""
from pathlib import Path
import sqlite3

db = sqlite3.connect(":memory:")
q = db.execute
db.executescript(Path(__file__).with_name("core.sql").read_text(encoding="utf-8"))
assert q("PRAGMA foreign_keys").fetchone() == (1,)
cases = []


def reject(sql, expected):
    try:
        q(sql)
    except sqlite3.IntegrityError as exc:
        if expected not in str(exc):
            raise
        cases.append(expected)
    else:
        raise AssertionError(sql)


for i, kind in enumerate(("library release release copy recording track track track file "
                          "entity entity link link file batch plan ban ban copy file file").split(), 1):
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)", (i,kind))
reject("INSERT INTO songs(id,title) VALUES(1,'x')","wrong object kind")
q("INSERT INTO libraries(id,name) VALUES(1,'x')")
q("INSERT INTO releases(id,title,identity_status) VALUES(2,'x','confirmed'),(3,'x','confirmed')")
q("INSERT INTO media(release_id,disc_no) VALUES(2,1),(3,1)")
q("INSERT INTO copies(id,library_id,release_id,rel_dir,path_key,spec) VALUES(4,1,2,'a','a','FLAC'),(19,1,2,'b','b','FLAC')")
q("INSERT INTO recordings(id) VALUES(5)")
q("""INSERT INTO tracks(id,release_id,disc_no,track_no,recording_id,title)
     VALUES(6,2,1,1,5,'x'),(7,2,1,2,NULL,'y'),(8,3,1,1,5,'x')""")
reject("UPDATE tracks SET track_no=1 WHERE id=7","UNIQUE")
q("""INSERT INTO files(id,copy_id,rel_path,path_key,kind,bytes,sha256)
     VALUES(9,4,'x','x','audio',100,zeroblob(32)),(20,19,'x','x','audio',100,zeroblob(32))""")
q("""INSERT INTO audio(file_id,codec,sample_rate,channels,sample_count,pcm_hash,hash_profile)
     SELECT id,'FLAC',44100,2,100,zeroblob(32),'PCM1' FROM files""")
seg = "INSERT INTO copy_tracks(copy_id,track_id,release_id,file_id,start_sample,end_sample) VALUES"
reject(seg+"(4,8,2,9,0,50)","FOREIGN KEY")
reject(seg+"(4,6,2,20,0,50)","FOREIGN KEY")
q(seg+"(4,6,2,9,0,50)")
reject(seg+"(4,7,2,9,49,90)","invalid segment")
q(seg+"(4,7,2,9,50,100)")
reject("UPDATE copy_tracks SET end_sample=51 WHERE track_id=6","invalid segment")
reject("UPDATE audio SET sample_count=99 WHERE file_id=9","invalid audio")
q("INSERT INTO entities VALUES(10,'group','a',NULL),(11,'group','b',NULL)")
edge = "INSERT INTO links(id,src,dst,kind,status) VALUES"
q(edge+"(12,10,11,'subunit','confirmed')")
reject(edge+"(13,11,10,'subunit','confirmed')","cycle")
q(edge+"(13,11,10,'subunit','pending')")
reject("UPDATE links SET status='confirmed' WHERE id=13","cycle")
q("""INSERT INTO files(id,copy_id,rel_path,path_key,kind,bytes,sha256)
     VALUES(14,4,'a.lrc','a.lrc','lrc',3200,randomblob(32)),
           (21,19,'a.lrc','a.lrc','lrc',3200,randomblob(32))""")
pub = "INSERT INTO track_lrc(copy_id,track_id,lrc_file_id,origin,text_state,timing_state) VALUES"
reject(pub+"(4,6,14,'asr','auto','auto')","CHECK")
reject(pub+"(4,6,14,'ocr','pending','auto')","CHECK")
reject(pub+"(4,6,14,'web','human','pending')","CHECK")
reject(pub+"(4,6,9,'local','human','human')","expected LRC")
reject(pub+"(4,6,21,'local','human','human')","FOREIGN KEY")
q(pub+"(4,6,14,'asr','human','auto')")
reject(pub+"(4,7,14,'web','auto','auto')","UNIQUE")
reject("UPDATE track_lrc SET lrc_file_id=9","expected LRC")
reject("UPDATE track_lrc SET text_state='auto'","CHECK")
q("UPDATE files SET state='changed' WHERE id=14")
assert q("SELECT lrc_file_id FROM track_lrc").fetchone()==(14,)
q("INSERT INTO batches(id,mode,state,created_ms) VALUES(15,'dry_run','open',1)")
q("""INSERT INTO plans(id,batch_id,target_library,target_dir,snapshot_hash,risk,state,summary_json,release_id)
     VALUES(16,15,1,'a',zeroblob(32),'green','draft','{}',2)""")
q("INSERT INTO inboxes(id,uuid,root,watch) VALUES(1,randomblob(16),'in',1)")
q("""INSERT INTO inputs(id,batch_id,inbox_id,path_key,rel_path,bytes,mtime_ms,state)
     VALUES(1,15,1,'a','a',100,1,'ready')""")
q("INSERT INTO plan_inputs VALUES(16,1)")
q("""INSERT INTO match_assessments(plan_id,release_id,snapshot_hash,profile,algorithm,album_score,
     coverage,runner_up,identity_status,grouping_ok,tracks_ok,blockers,factors)
     VALUES(16,2,zeroblob(32),'commercial','v1',0.97,0.80,0.70,'confirmed',1,1,'[]','{}')""")
q("""INSERT INTO track_matches VALUES(16,1,2,1,1,6,1.0,0,'matched'),
     (16,2,2,1,2,7,0.98,20,'matched')""")
reject("UPDATE plans SET state='executing'","invalid archive transition")
q("UPDATE batches SET mode='conservative'")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE batches SET mode='standard'")
reject("UPDATE plans SET risk='red',state='approved'","CHECK")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(28,randomblob(16),'candidate',1)")
q("""INSERT INTO candidates(id,target,domain,payload,state) VALUES(28,16,'album','{}','accepted')""")
def local_fact(i, field, key, method):
    q("""INSERT INTO evidence(id,uuid,input_id,field,scope,locator,method,observed_ms,content_hash,
        grade,upstream_key,summary,verification)
        VALUES(?,randomblob(16),1,?,'disc','1',?,1,randomblob(32),'S',?,'sample','verified')""",
        (i,field,method,key))


local_fact(1,'title','disc-1','cue')
q("INSERT INTO candidate_evidence VALUES(28,1,'indirect','support',1)")
q("INSERT INTO match_evidence VALUES(16,0,28,1,'album')")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE candidate_evidence SET directness='direct'")
q("UPDATE evidence SET verification='pending'")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE evidence SET verification='verified'")
q("UPDATE inboxes SET import_mode='conservative'")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE inboxes SET import_mode='inherit'")
q("""INSERT INTO ui_workspaces VALUES('main','main',15,16,1,1,'{}',1),
    ('portrait','inspector',15,16,1,1,'{}',1)""")
reject("UPDATE ui_workspaces SET revision=3 WHERE window_key='main'","stale workspace")
q("UPDATE ui_workspaces SET revision=2 WHERE window_key='main' AND revision=1")
assert q("UPDATE ui_workspaces SET revision=2 WHERE window_key='main' AND revision=1").rowcount==0
assert q("SELECT revision FROM ui_workspaces WHERE window_key='portrait'").fetchone()==(1,)
edit = """INSERT INTO review_edits VALUES(16,1,1,randomblob(16),'edit',
          '[{"field":"event_name","op":"fill","value":"C105"}]',1)"""
reject(edit.replace("16,1,1","16,1,2"),"stale or frozen draft")
q(edit)
reject(edit,"stale or frozen draft")
reject("UPDATE review_edits SET revision=2","append a new edit")
reject("DELETE FROM review_edits","append a new edit")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("INSERT INTO review_edits VALUES(16,2,1,randomblob(16),'discard','[]',2)")
hold = "INSERT INTO review_holds(target,wake_on,created_ms) VALUES(16,'evidence',1)"
reject(hold.replace("evidence","date"),"CHECK")
q(hold)
reject(hold,"UNIQUE")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE review_holds SET released_ms=2 WHERE target=16")
q("UPDATE plans SET state='approved'")
reject(edit.replace("16,1,1","16,3,1"),"stale or frozen draft")
q("""INSERT INTO decisions(uuid,target,action,change_json,actor,created_ms)
     VALUES(randomblob(16),5,'ban','{}','user',1),(randomblob(16),5,'revoke','{}','user',2),
     (randomblob(16),5,'ban','{}','user',3)""")
reject("DELETE FROM decisions","append-only")
ban = "INSERT INTO bans(id,target,domain,provider,item_key,reason,decision_seq) VALUES"
q(ban+"(17,5,'lyrics','a','1','incorrect',1)")
reject(ban+"(18,5,'lyrics','a','1','incorrect',3)","UNIQUE")
q("UPDATE bans SET revoked_seq=2 WHERE id=17")
q(ban+"(18,5,'lyrics','a','1','incorrect',3)")
for i,kind in [(22,'release_group'),(23,'release'),(24,'rule'),(25,'file'),(26,'art'),(27,'candidate')]:
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)",(i,kind))
q("INSERT INTO release_groups(id,title) VALUES(22,'x')")
reject("INSERT INTO releases(id,title,identity_status) VALUES(23,'x','unresolved')","CHECK")
q("INSERT INTO releases(id,group_id,title,identity_status) VALUES(23,22,'x','unresolved')")
for col in ("edition","media","catalog_no","barcode"):
    reject(f"UPDATE releases SET {col}='1' WHERE id=23","CHECK")
reject("INSERT INTO media(release_id,disc_no,catalog_no) VALUES(23,1,'C')","unverified disc")
q("UPDATE plans SET state='draft' WHERE id=16")
q("UPDATE releases SET group_id=22,identity_status='unresolved' WHERE id=2")
reject("UPDATE media SET catalog_no='C' WHERE release_id=2","unverified disc")
q("INSERT INTO files(id,copy_id,kind,rel_path,path_key,bytes) VALUES(25,4,'cover','cover.jpg','cover.jpg',500)")
q("""INSERT INTO artworks(id,copy_id,file_id,sha256,status,scope)
     VALUES(26,4,25,randomblob(32),'candidate','edition')""")
reject("UPDATE artworks SET status='approved'","unverified artwork")
q("UPDATE artworks SET scope='shared',status='approved'")
q("""INSERT INTO candidates(id,target,domain,payload,state) VALUES(27,16,'edition','{}','review')""")
local_fact(2,'catalog_no','scan-1','ocr')
q("INSERT INTO candidate_evidence VALUES(27,2,'direct','neutral',1)")
q("INSERT INTO match_evidence VALUES(16,1,27,2,'edition')")
reject("INSERT INTO track_matches VALUES(16,3,2,1,3,8,1,0,'matched')","FOREIGN KEY")
reject("INSERT INTO track_matches VALUES(16,3,2,1,2,NULL,NULL,NULL,'extra')","UNIQUE")
approve = "UPDATE plans SET state='approved' WHERE id=16"
reject(approve,"batch not authorized")  # stale identification
q("UPDATE match_assessments SET identity_status='unresolved'")
reject(approve,"batch not authorized")  # standard mode alone is insufficient
q("UPDATE batches SET mode='conservative'")
q("UPDATE plans SET risk='yellow' WHERE id=16")
reject("UPDATE plans SET state='approved',approval_seq=1 WHERE id=16","batch not authorized")
q("""INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json)
     VALUES(randomblob(16),16,'accept_unresolved','user',4,json_object('snapshot',hex(zeroblob(32))))""")
q("UPDATE plans SET approval_seq=4,state='approved' WHERE id=16")
reject("UPDATE plans SET snapshot_hash=randomblob(32),state='executing' WHERE id=16","batch not authorized")
q("""INSERT INTO decisions(uuid,target,action,actor,field,created_ms,change_json)
     VALUES(randomblob(16),1,'enable_unresolved_auto','user','commercial',5,
            json_object('validated',1,'algorithm','v1'))""")
q("UPDATE plans SET approval_seq=NULL,validation_seq=5,risk='green',state='draft' WHERE id=16")
reject(approve,"batch not authorized")  # never bypass conservative mode
q("UPDATE batches SET mode='standard'")
for change in ("profile='doujin'", "algorithm='v2'", "runner_up=NULL", "runner_up=0.94",
               "album_score=0.93", "coverage=0.20", "tracks_ok=0", "grouping_ok=0",
               "blockers=json_array('conflict')"):
    q("SAVEPOINT sample")
    q("UPDATE match_assessments SET "+change)
    reject(approve,"batch not authorized")
    q("ROLLBACK TO sample")
    q("RELEASE sample")
q("UPDATE track_matches SET state='missing',input_id=NULL WHERE ordinal=2")
reject(approve,"batch not authorized")
q("UPDATE track_matches SET state='matched',input_id=1 WHERE ordinal=2")
q(approve)
execute_plan = "UPDATE plans SET state='executing' WHERE id=16"
new_run = "INSERT INTO archive_runs VALUES(1,randomblob(16),15,1,8,NULL)"
item = "INSERT INTO archive_run_items VALUES(1,16,0,zeroblob(32),NULL,5)"
seal = "UPDATE archive_runs SET sealed_ms=9 WHERE id=1"
disable = """INSERT INTO decisions(uuid,target,action,actor,field,created_ms,change_json)
             VALUES(randomblob(16),1,'disable_unresolved_auto','user','commercial',6,'{}')"""
q("SAVEPOINT first_run")
reject(execute_plan,"batch not authorized")
reject(new_run.replace("8,NULL","8,9"),"new run must be open")
q(new_run)
reject(seal,"incomplete or sealed run")
reject(item.replace("zeroblob","randomblob"),"invalid submission item")
reject(item.replace("NULL,5","NULL,NULL"),"invalid submission item")
q(item)
reject(execute_plan,"batch not authorized")
q(seal)
reject(seal,"incomplete or sealed run")
reject("DELETE FROM archive_run_items","frozen selection")
reject("UPDATE plans SET target_dir='changed' WHERE id=16","frozen selection")
q(execute_plan)
q(disable)
reject("UPDATE plans SET state='committed' WHERE id=16","batch not authorized")
q("ROLLBACK TO first_run")
q("RELEASE first_run")
q(disable)
q("UPDATE plans SET state='draft' WHERE id=16")
q("UPDATE match_assessments SET profile='doujin'")
q("""INSERT INTO decisions(uuid,target,action,actor,field,created_ms,change_json)
     VALUES(randomblob(16),1,'enable_unresolved_auto','user','doujin',7,
            json_object('validated',1,'algorithm','v1'))""")
q("UPDATE plans SET state='approved',validation_seq=7 WHERE id=16")
q(new_run)
q(item.replace("NULL,5","NULL,7"))
q(seal)
reject("UPDATE plans SET state='committed' WHERE id=16","invalid archive transition")
q(execute_plan)
q("UPDATE plans SET state='committed',copy_id=4 WHERE id=16")
reject("UPDATE plans SET state='draft' WHERE id=16","frozen selection")
reject("INSERT INTO rules VALUES(24,NULL,1,1,'{}',4)","rule not approved")
q("INSERT INTO rules VALUES(24,NULL,1,0,'{}',NULL)")
q("""INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json)
     VALUES(randomblob(16),24,'approve_rule','user',8,'{}')""")
q("UPDATE rules SET enabled=1,approval_seq=8")
reject("UPDATE rules SET inbox_id=1","rule not approved")
q("UPDATE rules SET enabled=0")

# The researcher and the source of a fact are separate. Reprints share an origin.
q("INSERT INTO source_profiles VALUES('official','publisher','A',1)")
q("INSERT INTO source_field_policies VALUES('official','title','S',1)")
reject("INSERT INTO source_field_policies VALUES('official','label','X',1)","CHECK")
q("INSERT INTO sources VALUES(1,'official','item-1','https://example.org/item',1)")
q("""INSERT INTO evidence(id,uuid,source_id,field,scope,locator,method,observed_ms,content_hash,
     grade,upstream_key,summary,verification) VALUES(3,randomblob(16),1,'title','album','h1','web',
     10,randomblob(32),'A','disc-1','x','verified')""")
q("INSERT INTO evidence_origins VALUES(3,1,'reprint'),(2,3,'suspected')")
reject("INSERT INTO evidence_origins VALUES(1,2,'derived')","circular evidence")
reject("INSERT INTO candidate_evidence VALUES(28,999,'direct','support',1)","FOREIGN KEY")
assert q("SELECT count(DISTINCT upstream_key) FROM evidence WHERE field='title'").fetchone()==(1,)
archive = """INSERT INTO evidence_archives(uuid,library_id,evidence_id,decision_seq,mime,bytes,
             sha256,saved_ms,state) VALUES(randomblob(16),1,3,?,'text/html',100,zeroblob(32),10,'present')"""
reject(archive.replace("?", "1"),"manual archive")
q("""INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json)
     SELECT randomblob(16),1,'archive_evidence','user',9,
     json_object('evidence',hex(uuid),'sha256',hex(zeroblob(32))) FROM evidence WHERE id=3""")
reject(archive.replace("?","9").replace("zeroblob(32)","randomblob(32)"),"manual archive")
q(archive,(9,))
assert q("SELECT rel_path FROM evidence_archives").fetchone()[0].startswith(".musica/evidence/")
reject("UPDATE evidence_archives SET bytes=1","immutable")
q("UPDATE evidence_archives SET state='missing'")

# Exercise local -> API -> interactive agent, with cancellation and stale callbacks.
for i, mode in enumerate(("local","api","agent"),1):
    q("""INSERT INTO ai_providers(id,uuid,mode,adapter,config_ref,enabled)
         VALUES(?,randomblob(16),?,'mock',?,?)""",(i,mode,mode,int(i!=2)))
for i, kind in ((29,"job"),(30,"candidate"),(31,"candidate")):
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)",(i,kind))
job = """INSERT INTO jobs(id,target,queue,provider_id,task,state,dedup_key,payload)
         VALUES(29,16,'local',1,'compare_candidates','pending','demo','{}')"""
reject(job.replace("'local',1","'api',1"),"FOREIGN KEY")
q(job)
run = """INSERT INTO ai_runs(id,uuid,job_id,provider_id,mode,route_revision,attempt,stage,
         model_id,prompt_version,policy_version,input_hash,exposure,state,started_ms)
         VALUES({id},randomblob(16),29,{p},'{mode}',{rev},1,'primary','model','v1','v1',
         zeroblob(32),'{exposure}','running',10)"""
q(run.format(id=1,p=1,mode="local",rev=1,exposure="local"))
switch = "UPDATE jobs SET queue='api',provider_id=2,route_revision=2 WHERE id=29"
reject(switch,"cancel active run")
reject("UPDATE ai_runs SET state='waiting_user' WHERE id=1","CHECK")
q("UPDATE ai_runs SET state='cancelled' WHERE id=1")
reject("UPDATE ai_runs SET state='completed' WHERE id=1","closed AI run")
reject(switch.replace("route_revision=2","route_revision=1"),"increase route revision")
q(switch)
api = run.format(id=2,p=2,mode="api",rev=2,exposure="public_metadata")
reject(api,"unavailable AI route")
q("UPDATE ai_providers SET enabled=1 WHERE id=2")
reject(api.replace("public_metadata","local"),"CHECK")
q(api)
q("UPDATE ai_runs SET state='completed' WHERE id=2")
claim = """INSERT INTO candidates(id,target,domain,run_id,claim_state,payload,state)
           VALUES(30,16,'album',2,'supported','{}','review')"""
q(claim)
q("UPDATE jobs SET queue='agent',provider_id=3,route_revision=3 WHERE id=29")
reject("UPDATE candidates SET state='accepted' WHERE id=30","stale AI result")
reject(claim.replace("30,16","31,16"),"stale AI result")
q(run.format(id=3,p=3,mode="agent",rev=3,exposure="public_metadata"))
q("UPDATE ai_runs SET state='waiting_user',turn=1,session_ref='opaque' WHERE id=3")
reject(switch,"cancel active run")
q("UPDATE ai_runs SET state='running',turn=2 WHERE id=3")
q("UPDATE ai_runs SET state='completed',finished_ms=11 WHERE id=3")
q(claim.replace("30,16","31,16").replace("'album',2","'album',3"))
assert q("SELECT id FROM current_ai_results").fetchall()==[(3,)]
reject("""INSERT INTO research_history(target,field,provider,query_hash,checked_ms,result)
          VALUES(16,'title','official',randomblob(32),11,'no_result')""","CHECK")
# Maintenance of an existing collection. No file I/O.
for i,kind in [(32,'maintenance'),(33,'maintenance'),(34,'maintenance'),(35,'backup'),
               (36,'maintenance'),(37,'maintenance'),(38,'maintenance'),(39,'maintenance')]:
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)",(i,kind))


def decide(target,action):
    return q("""INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json)
        VALUES(randomblob(16),?,?,'user',20,json_object('snapshot',hex(zeroblob(32))))""",
        (target,action)).lastrowid


pref = decide(4,'prefer_copy')
q("INSERT INTO copy_preferences VALUES(1,2,4,NULL,?)",(pref,))
q("INSERT INTO copy_preferences VALUES(2,2,4,6,?)",(pref,))
reject(f"INSERT INTO copy_preferences VALUES(3,2,19,NULL,{pref})","UNIQUE")
reject(f"INSERT INTO copy_preferences VALUES(3,2,19,7,{pref})","FOREIGN KEY")
reject("INSERT INTO copy_relations(old_copy,new_copy,relation,status,evidence_json) VALUES(4,4,'upgrade','candidate','{}')","CHECK")
reject("INSERT INTO copy_relations(old_copy,new_copy,relation,status,evidence_json) VALUES(4,19,'replacement','confirmed','{}')","CHECK")
q("INSERT INTO tag_snapshots VALUES(9,1,'{}',1)")
q("INSERT INTO file_overrides VALUES(9,'TITLE',json_array('custom'),?,20)",(decide(9,'override'),))
reject("INSERT INTO file_overrides VALUES(9,'title','[]',1,20)","UNIQUE")
reject("INSERT INTO file_overrides VALUES(9,'GENRE','{}',1,20)","CHECK")
change = """INSERT INTO external_changes(uuid,copy_id,file_id,base_revision,db_revision,detected_ms,
          kind,observed_hash,audio_check,diff_json,state)
          VALUES(randomblob(16),4,9,1,1,20,'tags',randomblob(32),'same','{}','accepted')"""
reject(change.replace("'same'","'different'"),"CHECK")
reject(change.replace("'same'","'unknown'"),"CHECK")
reject(change.replace("4,9,1","4,9,2"),"FOREIGN KEY")
q(change)
reject("UPDATE track_lrc SET origin='external',timing_state='external',locked=0","CHECK")
q("UPDATE track_lrc SET origin='external',timing_state='external',text_state='external',locked=1")

draft = """INSERT INTO maintenance_plans(id,batch_id,copy_id,release_id,track_id,input_id,action,
 snapshot_hash,scope_json,blocked,match_result,overlap,state)
 VALUES(?,15,?,2,6,1,?,zeroblob(32),json_object('verified_match',1),0,?,?,'draft')"""
for mid,copy,action,spec,overlap in [(32,19,'fill','same_spec',0),(33,19,'fill','mixed',0),
        (34,4,'retire',None,0),(36,19,'fill','same_spec',1),(37,4,'fill','same_spec',0),
        (38,4,'rearchive',None,0),(39,19,'fill','same_spec',0)]:
    q(draft,(mid,copy,action,spec,overlap))
approve_m = "UPDATE maintenance_plans SET state='approved' WHERE id="
reject(approve_m+"32","maintenance not authorized")  # unresolved edition
q("UPDATE releases SET identity_status='confirmed' WHERE id=2")
q("UPDATE batches SET mode='conservative'")
reject(approve_m+"32","maintenance not authorized")
q("UPDATE batches SET mode='standard'")
q("UPDATE inboxes SET import_mode='conservative'")
reject(approve_m+"32","maintenance not authorized")
q("UPDATE inboxes SET import_mode='inherit'")
for mid in (33,34,36,38):
    reject(approve_m+str(mid),"maintenance not authorized")
q("UPDATE files SET state='missing' WHERE id=9")
reject(approve_m+"37","slot already collected")
q("UPDATE files SET state='present' WHERE id=9")
reject("UPDATE maintenance_plans SET state='executing' WHERE id=32","invalid maintenance")
q(approve_m+"32")
reject(approve_m+"39","UNIQUE")
q("UPDATE maintenance_plans SET state='executing' WHERE id=32")
commit_m = "UPDATE maintenance_plans SET state='committed' WHERE id="
reject(commit_m+"32","missing fill provenance")
q(seg+"(19,6,2,20,0,100)")
q("""INSERT INTO track_provenance(copy_id,track_id,revision,file_id,input_id,maintenance_id,source,event,recorded_ms)
     VALUES(19,6,1,20,1,32,'test','fill',30)""")
q(commit_m+"32")
reject("UPDATE maintenance_plans SET state='approved',approval_seq=1 WHERE id=34","maintenance not authorized")
q("UPDATE maintenance_plans SET state='approved',approval_seq=? WHERE id=34",(decide(34,'approve_maintenance'),))
q("UPDATE maintenance_plans SET state='executing' WHERE id=34")
reject(commit_m+"34","verified original backup")
q("""INSERT INTO backups(id,kind,batch_id,destination,state,created_ms,verified_ms,remind_ms)
     VALUES(35,'original',15,'test','verified',30,40,1000)""")
reject("UPDATE maintenance_plans SET backup_id=35,state='committed' WHERE id=34","verified original backup")
q("UPDATE backups SET remind_ms=verified_ms+2592000000 WHERE id=35")
q("UPDATE maintenance_plans SET backup_id=35,state='committed' WHERE id=34")
op = """INSERT INTO operations(plan_id,maintenance_id,step,action,state,recovery_json)
        VALUES(NULL,34,1,'backup','done','{}')"""
reject(op.replace("NULL,34","16,34"),"CHECK")
q(op)

# A quality assessment must match the exact audio and CUE range.
assessment = """INSERT INTO quality_assessments VALUES(4,6,9,zeroblob(32),'PCM1',0,50,
                'unknown','suspected',NULL,'{"method":"demo"}',40,NULL)"""
reject(assessment.replace("0,50","0,100"),"invalid quality input")
reject(assessment.replace("PCM1","PCM2"),"invalid quality input")
q(assessment)
assert q("SELECT track_id FROM current_quality").fetchall()==[(6,)]
q("UPDATE copy_tracks SET end_sample=49 WHERE copy_id=4 AND track_id=6")
assert not q("SELECT 1 FROM current_quality").fetchall()
q("UPDATE copy_tracks SET end_sample=50 WHERE copy_id=4 AND track_id=6")
q("UPDATE audio SET pcm_hash=randomblob(32) WHERE file_id=9")
assert not q("SELECT 1 FROM current_quality").fetchall()
q("UPDATE audio SET pcm_hash=zeroblob(32) WHERE file_id=9")

# Same alias can name several entities. History may branch within one session.
for i,kind in enumerate(("quality_profile","playlist","playlist","saved_query"),40):
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)",(i,kind))
q("INSERT INTO search_aliases VALUES(10,'AB','ab',1),(11,'AB','ab',1)")
reject("INSERT INTO search_aliases VALUES(10,'AB','ab',2)","UNIQUE")
q("INSERT INTO query_history VALUES(zeroblob(16),1,NULL,'quick','AB',1,'{}',1,2)")
q("INSERT INTO query_history VALUES(zeroblob(16),2,1,'builder',NULL,1,'{}',2,1)")
reject("INSERT INTO query_history VALUES(randomblob(16),2,1,'natural',NULL,1,'{}',2,1)","FOREIGN KEY")
reject("INSERT INTO saved_queries VALUES(43,'q','music',NULL,0,'{}')","CHECK")
reject("INSERT INTO saved_queries VALUES(43,'q','music',NULL,1,'[]')","CHECK")
q("INSERT INTO saved_queries VALUES(43,'q','music',NULL,1,'{}')")
reject("INSERT INTO quality_profiles VALUES(43,'q','balanced',1,'{}')","wrong object kind")
q("INSERT INTO quality_profiles VALUES(40,'q','balanced',1,'{}')")
q("INSERT INTO playlists(id,name,kind) VALUES(41,'s','static')")
reject("INSERT INTO playlists(id,name,kind) VALUES(42,'s','smart')","CHECK")
reject("UPDATE playlists SET query_json='{}' WHERE id=41","CHECK")
q("""INSERT INTO playlists(id,name,kind,query_version,query_json,profile_id,scenario,dedup,selection_scope)
     VALUES(42,'s','smart',1,'{}',40,'theme','recording','library')""")
reject("UPDATE playlists SET kind='static' WHERE id=42","freeze into a new playlist")
q("INSERT INTO playlist_dependencies(playlist_id,topic) VALUES(42,'catalog')")
reject("INSERT INTO playlist_dependencies(playlist_id,topic) VALUES(41,'catalog')","FOREIGN KEY")
item = "INSERT INTO playlist_items(playlist_id,list_kind,position,copy_id,track_id,file_id,matched_track_id) VALUES"
fixed = item+"(41,'fixed',0,4,6,9,NULL)"
original = item+"(42,'last_result',0,4,6,9,8)"
upgrade = item+"(42,'last_result',0,19,6,20,8)"
other = item+"(42,'last_result',1,4,7,9,NULL)"
reject(fixed.replace("'fixed'","'last_result'"),"FOREIGN KEY")
reject(original.replace("9,8","20,8"),"invalid playlist file")
reject(original.replace("9,8","9,7"),"different recording")
q(fixed)
q(original)
reject("UPDATE playlist_items SET copy_id=19,file_id=20 WHERE playlist_id=41","replace item explicitly")
refresh = "DELETE FROM playlist_items WHERE playlist_id=42 AND list_kind='last_result'"
q(refresh)
q(upgrade)
assert q("SELECT playlist_id,file_id FROM playlist_items ORDER BY playlist_id").fetchall()==[(41,9),(42,20)]
q(refresh)
override = "INSERT INTO playlist_overrides(playlist_id,action,scope,file_id,track_id,decision_seq) VALUES"
pin = override+f"(42,'pin','file',9,6,{decide(42,'pin')})"
reject(pin.replace("(42,","(41,"),"FOREIGN KEY")
reject(pin.replace("9,6","20,7"),"invalid override file")
q(pin)
reject(upgrade,"pinned playlist item")
q(original)
reject("UPDATE playlist_overrides SET file_id=20","replace override")
q(refresh)
q("DELETE FROM playlist_overrides WHERE playlist_id=42")
q(override+f"(42,'exclude','file',9,6,{decide(42,'exclude')})")
reject(original,"excluded playlist item")
q(other)  # adjacent CUE track remains available
q(upgrade)
q(refresh)
q("""INSERT INTO playlist_overrides(playlist_id,action,scope,recording_id,decision_seq)
     VALUES(42,'exclude','recording',5,?)""",(decide(42,'exclude'),))
reject(upgrade,"excluded playlist item")
export = """INSERT INTO playlist_exports(playlist_id,library_id,destination,path,result_revision,auto_update,state)
            VALUES(42,1,'managed','x.m3u8',1,1,'pending')"""
reject(export.replace("managed","user"),"CHECK")
q(export)
reject(export,"UNIQUE")
reject("UPDATE playlist_exports SET state='ready'","CHECK")
q("UPDATE playlist_exports SET state='ready',sha256=zeroblob(32),exported_ms=42")

# Two approved plans in a conservative batch can be executed independently.
for i,kind in [(44,'batch'),(45,'plan'),(46,'plan')]:
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),?,1)",(i,kind))
q("INSERT INTO batches VALUES(44,'conservative','test','history','open',50,NULL)")
for pid in (45,46):
    q("""INSERT INTO plans(id,batch_id,target_library,target_dir,snapshot_hash,risk,state,summary_json,release_id)
        VALUES(?,44,1,?,zeroblob(32),'green','draft','{}',2)""",(pid,str(pid)))
    q("""INSERT INTO match_assessments(plan_id,release_id,snapshot_hash,profile,algorithm,
        identity_status,coverage,grouping_ok,tracks_ok,blockers,factors)
        VALUES(?,2,zeroblob(32),'commercial','v1','confirmed',1,1,1,'[]','{}')""",(pid,))
    q("UPDATE plans SET state='approved',approval_seq=? WHERE id=?",(decide(pid,'approve_plan'),pid))
reject("INSERT INTO plan_inputs VALUES(45,1)","different input batch")
part = """INSERT INTO archive_run_items SELECT ?,id,0,snapshot_hash,approval_seq,validation_seq
          FROM plans WHERE id=?"""
for pid in (45,46):
    q("INSERT INTO archive_runs VALUES(?,randomblob(16),44,1,51,NULL)",(pid,))
    if pid==45:
        reject(part.replace("?,id","45,id").replace("id=?","id=16"),"invalid submission item")
    q(part,(pid,pid))
    q("UPDATE archive_runs SET sealed_ms=52 WHERE id=?",(pid,))
    if pid==45:
        reject("UPDATE plans SET state='executing' WHERE id=46","batch not authorized")
    q("UPDATE plans SET state='executing' WHERE id=?",(pid,))
    q("UPDATE plans SET state='committed' WHERE id=?",(pid,))
    if pid==45:
        assert q("SELECT state FROM plans WHERE id=46").fetchone()==('approved',)
assert q("SELECT count(*) FROM archive_runs WHERE batch_id=44 AND sealed_ms IS NOT NULL").fetchone()==(2,)

# Only the live generation can finish, refresh checkpoints or hold a resource.
for jid in range(47,52):
    q("INSERT INTO objects(id,uuid,kind,created_ms) VALUES(?,randomblob(16),'job',10)",(jid,))
create_job = """INSERT INTO jobs(id,queue,task,state,dedup_key,resume_policy,payload)
    VALUES(47,'io','prepare','pending','prepare','confirm','{}')"""
reject(create_job.replace("'io'","'audio'"),"CHECK")
reject(create_job.replace("'pending'","'running'"),"worker claim required")
q(create_job)
for jid,queue,task,policy in [(48,'audio','align','manual_audio'),(49,'io','publish','confirm'),
                              (50,'io','fetch','light'),(51,'io','cover','light')]:
    q("""INSERT INTO jobs(id,queue,task,state,dedup_key,resume_policy,payload)
        VALUES(?,?,?,'pending',?,?,'{}')""",(jid,queue,task,task,policy))
reject("UPDATE jobs SET priority=6 WHERE id=47","CHECK")
reject("UPDATE jobs SET state='running' WHERE id=47","worker claim required")
reject("UPDATE jobs SET state='retry_wait',wait_reason='network' WHERE id=47","CHECK")
q("INSERT INTO job_deps VALUES(48,47,'block'),(49,48,'block'),(50,51,'continue')")
reject("INSERT INTO job_deps VALUES(47,49,'block')","dependency cycle")
q("UPDATE jobs SET state='failed' WHERE id=51")
claim_job = """INSERT INTO job_attempts(job_id,generation,session_uuid,worker,route_revision,input_hash,
    gpu_generation,start_seq,started_ms,heartbeat_ms,lease_until)
    VALUES({job},{gen},zeroblob(16),'worker',1,zeroblob(32),{gpu},{auth},100,100,200)"""


def start(jid, gen=1, gpu="NULL", auth="NULL"):
    return claim_job.format(job=jid,gen=gen,gpu=gpu,auth=auth)


reject(start(49),"not ready")
q(start(47))
q(start(50))  # optional predecessor failed
q("INSERT INTO resource_leases VALUES('disk:1',1,47,1)")
reject("INSERT INTO resource_leases VALUES('disk:1',1,50,1)","UNIQUE")
q("INSERT INTO job_checkpoints VALUES(47,'probe',1,140,'{}',NULL,NULL)")
reject("UPDATE job_checkpoints SET saved_ms=200 WHERE job_id=47","stale checkpoint")
reject("UPDATE job_attempts SET heartbeat_ms=201,lease_until=300 WHERE job_id=47","expired attempt")
q("UPDATE job_attempts SET outcome='interrupted',finished_ms=201 WHERE job_id=47")
assert q("SELECT state FROM jobs WHERE id=47").fetchone()==("recovering",)
assert not q("SELECT 1 FROM resource_leases").fetchone()
reject("INSERT INTO resource_leases VALUES('disk:1',1,47,1)","inactive lease")
q("INSERT INTO resource_leases VALUES('disk:1',1,50,1)")
q("UPDATE job_attempts SET outcome='paused',finished_ms=175 WHERE job_id=50")
reject(start(47,2),"not ready")
q("UPDATE jobs SET state='pending' WHERE id=47")
reject(start(47),"not ready")
q(start(47,2).replace("100,100,200","220,220,350"))
reject("UPDATE job_checkpoints SET saved_ms=235 WHERE job_id=47","stale checkpoint")
q("UPDATE job_checkpoints SET generation=2,saved_ms=235 WHERE job_id=47")
reject("UPDATE job_attempts SET heartbeat_ms=150 WHERE job_id=47 AND generation=1","closed or expired")
q("UPDATE job_attempts SET outcome='completed',finished_ms=240 WHERE job_id=47 AND generation=2")

# GPU availability alone never authorizes a batch. A new app session needs a new click.
q("INSERT INTO gpu_owner VALUES(1,'audio',zeroblob(16),1,'ready',180)")
reject("INSERT INTO gpu_owner VALUES(1,'text',zeroblob(16),2,'ready',180)","UNIQUE")
reject(start(48,gpu=1),"not authorized")
audio_auth = """INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json)
    VALUES(randomblob(16),48,'start_audio','user',90,
    json_object('session',hex(zeroblob(16)),'input',hex(zeroblob(32))))"""
previous = q(audio_auth.replace("hex(zeroblob(16))","hex(randomblob(16))")).lastrowid
reject(start(48,1,1,previous),"not authorized")
manual = q(audio_auth).lastrowid
audio_start = start(48,1,1,manual)
reject(audio_start.replace("zeroblob(32)","randomblob(32)"),"not authorized")
reject(start(48,1,2,manual),"not authorized")
q("UPDATE gpu_owner SET owner='text'")
reject(audio_start,"not authorized")
q("UPDATE gpu_owner SET owner='audio'")
q(audio_start)
reject("INSERT INTO job_checkpoints VALUES(48,'align',1,181,'{}',NULL,NULL)","stale checkpoint")
q("INSERT INTO job_checkpoints VALUES(48,'align',1,150,'{}','temp-1',zeroblob(32))")
q("UPDATE gpu_owner SET generation=2")
reject("UPDATE job_attempts SET outcome='completed',finished_ms=155 WHERE job_id=48","stale completion")
q("UPDATE job_attempts SET outcome='interrupted',finished_ms=155 WHERE job_id=48")
q("UPDATE jobs SET state='pending' WHERE id=48")
q("""INSERT INTO decisions(uuid,target,action,actor,created_ms,change_json,reverses)
    VALUES(randomblob(16),48,'revoke','user',156,'{}',?)""",(manual,))
reject(start(48,2,2,manual),"not authorized")
q("UPDATE gpu_owner SET lease_until=400")
q(start(48,2,2,q(audio_auth).lastrowid).replace("100,100,200","250,250,350"))
q("UPDATE job_attempts SET outcome='completed',finished_ms=260 WHERE job_id=48 AND generation=2")
q("DELETE FROM gpu_owner")
q(start(49).replace("100,100,200","270,270,390"))
q("UPDATE job_attempts SET outcome='completed',finished_ms=280 WHERE job_id=49")
reject("INSERT INTO provider_limits(scope,max_parallel,interval_ms) VALUES('site',0,0)","CHECK")
reject("INSERT INTO scheduler_events VALUES(1,zeroblob(16),47,9,240,'pause','{}')","FOREIGN KEY")
assert not q("PRAGMA foreign_key_check").fetchall()
assert q("PRAGMA integrity_check").fetchone() == ("ok",)
print("PASS:",len(cases),"expected rejections, valid inserts and updates, integrity and foreign keys")
db.close()
