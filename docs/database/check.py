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
q("INSERT INTO releases(id,title) VALUES(2,'x'),(3,'x')")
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
q("""INSERT INTO plans(id,batch_id,target_library,target_dir,snapshot_hash,risk,state,summary_json)
     VALUES(16,15,1,'a',zeroblob(32),'green','draft','{}')""")
reject("UPDATE plans SET state='executing'","batch not authorized")
q("UPDATE batches SET mode='conservative'")
reject("UPDATE plans SET state='approved'","batch not authorized")
q("UPDATE batches SET mode='standard'")
reject("UPDATE plans SET risk='red',state='approved'","CHECK")
q("UPDATE plans SET state='approved'")
q("""INSERT INTO decisions(uuid,target,action,change_json,actor,created_ms)
     VALUES(randomblob(16),5,'ban','{}','user',1),(randomblob(16),5,'revoke','{}','user',2),
     (randomblob(16),5,'ban','{}','user',3)""")
reject("DELETE FROM decisions","append-only")
ban = "INSERT INTO bans(id,target,domain,provider,item_key,reason,decision_seq) VALUES"
q(ban+"(17,5,'lyrics','a','1','incorrect',1)")
reject(ban+"(18,5,'lyrics','a','1','incorrect',3)","UNIQUE")
q("UPDATE bans SET revoked_seq=2 WHERE id=17")
q(ban+"(18,5,'lyrics','a','1','incorrect',3)")
assert not q("PRAGMA foreign_key_check").fetchall()
assert q("PRAGMA integrity_check").fetchone() == ("ok",)
print("PASS:",len(cases),"expected rejections, valid inserts and updates, integrity and foreign keys")
db.close()
