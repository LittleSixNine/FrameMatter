use super::*;
#[cfg(test)]
mod cases {
    #[test]
    fn recycle_only_valid_removed_project() {
        let root = std::env::temp_dir().join(format!("fm-recycle-{}", token()));
        let db=Projects(root.clone());
        let a=db.run("new","",json!("test")).unwrap();
        let a=a.as_str().unwrap();
        assert!(db.removed_record("../file").is_err());
        assert!(db.removed_record(a).is_err());
        db.run("archive",a,Value::Null).unwrap();
        let target=db.removed_record(a).unwrap();
        assert_eq!(target,root.join(format!("{a}.fmremoved")));
        db.run("unarchive",a,Value::Null).unwrap();
        assert!(db.removed_record(a).is_err());
        fs::write(&target,b"bad").unwrap();
        assert!(db.removed_record(a).is_err());
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn archive_roundtrip_and_failed_second_publish() {
        let dir=std::env::temp_dir().join(format!("fm-set-{}",token()));
        let db=Projects(dir.clone());
        let cmd=|op,id|db.run(op,id,Value::Null);
        let a=db.run("new","",json!("a")).unwrap();
        db.run("new","",json!("b")).unwrap();
        let key=cmd("backup_all","").unwrap();
        let id=key.as_str().unwrap();
        let path=dir.join(format!("{id}.fmset"));
        let good=fs::read(&path).unwrap();
        let mut damaged:Value=serde_json::from_slice(&good).unwrap();
        damaged["projects"][1]["selection"]=json!("absent");
        fs::write(&path,serde_json::to_vec(&damaged).unwrap()).unwrap();
        assert!(cmd("restore_all",id).is_err());
        assert_eq!(cmd("list","").unwrap().as_array().unwrap().len(),3);
        fs::write(&path,good).unwrap();
        let restored=cmd("restore_all",id).unwrap();
        let again=cmd("restore_all",id).unwrap();
        assert_ne!(again,restored);
        assert_eq!(cmd("list","").unwrap().as_array().unwrap().len(),7);
        let bad=dir.join("conflict.json");
        let first=dir.join("first.json");
        fs::write(&bad,b"keep").unwrap();
        assert!(publish_copies(vec![(first.clone(),b"ok".to_vec()),(bad.clone(),vec![])]).is_err());
        assert!(!first.exists());
        assert_eq!(fs::read(&bad).unwrap(),b"keep");
        let old=a.as_str().unwrap();
        cmd("archive",old).unwrap();
        assert!(cmd("open",old).is_err());
        cmd("unarchive",old).unwrap();
        assert_eq!(cmd("open",old).unwrap()["title"],"a");
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn offline_restore_keeps_selection_and_repairs_a_folder_then_a_renamed_source() {
        let dir = std::env::temp_dir().join(format!("fm-relocate-{}", token()));
        fs::create_dir(&dir).unwrap();
        let db = Projects(dir.join("projects"));
        let key = db.run("new","",json!("offline")).unwrap();
        let id = key.as_str().unwrap();
        let a = dir.join("one.tif");
        let b = dir.join("two.tif");
        fs::write(&a, b"aa").unwrap();
        fs::write(&b, b"bb").unwrap();
        let roll = json!([entry(&a),entry(&b)]);
        let mut queue = json!({"frames":roll,"selection":b,"picked":[a,b]});
        db.run("queue",id,queue.clone()).unwrap();
        let edit=json!({"schemaVersion":3,"params":{"exposureCompensationEV":1.25},"state":{"processed":{}},"geometry":{},"decode":{},"adjustments":{}});
        db.run("edit",id,json!({"path":b,"edit":edit})).unwrap();
        let pair=dir.join("test.spektrapair");
        let mut two=edit.clone();
        two["params"]["pair"]=json!({"left":{"path":a},"right":{"path":b}});
        db.run("edit",id,json!({"path":pair,"edit":two})).unwrap();
        db.run("cover",id,json!(b)).unwrap();
        let snapshot=db.run("backup",id,Value::Null).unwrap();
        let next=dir.join("moved");
        fs::create_dir(&next).unwrap();
        let x=next.join("one.tif");
        let y=next.join("renamed.tif");
        fs::rename(&a,&x).unwrap();
        fs::rename(&b,&y).unwrap();
        fs::write(next.join("two.tif"),b"cc").unwrap();
        let restored=db.run("restore",snapshot.as_str().unwrap(),Value::Null).unwrap();
        let restored=restored.as_str().unwrap();
        let cmd=|op:&str,v|db.run(op,restored,v);
        assert_eq!(cmd("open",Value::Null).unwrap()["offline"].as_array().unwrap().len(),2);
        queue["selection"]=Value::Null;
        queue["picked"]=json!([]);
        cmd("queue",queue).unwrap();
        assert_eq!(cmd("open",Value::Null).unwrap()["selection"],json!(b));
        let reply=cmd("relink_folder",json!(next)).unwrap();
        assert_eq!(reply["linked"],1);
        assert_eq!(cmd("open",Value::Null).unwrap()["offline"],json!([b]));
        cmd("relink",json!({"from":b,"to":y})).unwrap();
        let doc=cmd("open",Value::Null).unwrap();
        assert_eq!(doc["selection"],json!(y));
        assert_eq!(doc["picked"],json!([x,y]));
        assert_eq!(doc["cover"],json!(y));
        assert_eq!(doc["offline"],json!([]));
        assert_eq!(cmd("load",json!(y)).unwrap()["params"]["exposureCompensationEV"],1.25);
        let holes=cmd("load",json!(pair)).unwrap();
        assert_eq!(holes["params"]["pair"]["left"]["path"],json!(x));
        assert_eq!(holes["params"]["pair"]["right"]["path"],json!(y));
        assert_eq!(fs::read(y).unwrap(),b"bb");
        assert_eq!(fs::read(next.join("two.tif")).unwrap(),b"cc");
        assert_eq!(db.run("open",id,Value::Null).unwrap()["cover"],json!(b));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn audit_separates_missing_changed_and_invalid_without_rewriting() {
        let root=std::env::temp_dir().join(format!("fm-audit-{}",token()));
        let db=Projects(root.join("Projects"));
        let key=db.run("new","",json!("audit")).unwrap();
        let id=key.as_str().unwrap();
        let valid=root.join("ok.tif");let missing=root.join("lost.tif");let changed=root.join("changed.tif");
        for p in [&valid,&missing,&changed]{fs::write(p,b"aa").unwrap()}
        db.run("queue",id,json!({"frames":list_images(&root).unwrap(),"selection":valid,"picked":[valid]})).unwrap();
        let path=db.0.join(format!("{id}.json"));
        let before=fs::metadata(&path).unwrap().modified().unwrap();
        fs::rename(&missing,root.join("moved")).unwrap();
        fs::write(&changed,b"bb").unwrap();
        fs::write(db.0.join(format!("{}.json",token())),b"bad").unwrap();
        let rows=db.run("audit","",Value::Null).unwrap();
        assert_eq!(rows.as_array().unwrap().len(),2);
        let doc=rows.as_array().unwrap().iter().find(|row|row["id"]==id).unwrap();
        assert_eq!(doc["offline"],json!([missing]));
        assert_eq!(doc["changed"],json!([changed]));
        assert!(rows.as_array().unwrap().iter().any(|row|row["error"].is_string()));
        assert_eq!(before,fs::metadata(&path).unwrap().modified().unwrap());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn automatic_history_keeps_only_verified_own_backups() {
        let dir = std::env::temp_dir().join(format!("fm-auto-{}", token()));
        let db = Projects(dir.clone());
        let new = |name| {
            db.run("new", "", json!(name))
                .unwrap()
                .as_str()
                .unwrap()
                .to_owned()
        };
        let a = new("A");
        let b = new("B");
        let save = |id, n| db.run("auto_backup", id, json!(n));
        assert_eq!(save(&a, 0).unwrap(), Value::Null);
        assert!(save(&a, 2).is_err());
        let manual = db.run("backup", &a, Value::Null).unwrap();
        let other = save(&b, 1).unwrap();
        let path = |v: &Value| dir.join(format!("{}.fmbackup", v.as_str().unwrap()));
        let intact = fs::read(path(&manual)).unwrap();
        let lookalike = dir.join(format!("{}.fmbackup", token()));
        fs::write(&lookalike, &intact).unwrap();
        let mut recent = Vec::new();
        for cap in [1, 3, 30, 5, 10, 1] {
            for n in 0..cap + 2 {
                let title = format!("A-{cap}-{n}");
                db.run("rename", &a, json!(title)).unwrap();
                let latest = save(&a, cap).unwrap();
                recent.push(latest.clone());
                while recent.len() > cap as usize {
                    assert!(!path(&recent.remove(0)).exists());
                }
                assert!(recent.iter().all(|k| path(k).is_file()));
                assert_eq!(read_doc(&path(&latest)).unwrap()["title"], title);
            }
        }
        save(&a, 0).unwrap();
        for file in [path(&manual), lookalike] {
            assert_eq!(fs::read(file).unwrap(), intact)
        }
        assert_eq!(read_doc(&path(&other)).unwrap()["title"], "B");
        let last = recent.last().unwrap().as_str().unwrap();
        let restored = db.run("restore", last, Value::Null).unwrap();
        assert_ne!(restored, a);
        let before = fs::read(path(recent.last().unwrap())).unwrap();
        fs::write(dir.join(format!("{a}.json")), b"{").unwrap();
        assert!(save(&a, 1).is_err());
        assert_eq!(fs::read(path(recent.last().unwrap())).unwrap(), before);
        fs::remove_dir_all(dir).unwrap();
    }
    use super::*;
    #[test]
    fn queue_of_100_keeps_last_good_backup_and_relinks_both_holes() {
        let dir = std::env::temp_dir().join(format!("fm-queue-{}", token()));
        fs::create_dir(&dir).unwrap();
        let db = Projects(dir.join("library"));
        let mut roll = vec![];
        for i in 0..100 {
            let path = dir.join(format!("frame-{i}.tif"));
            fs::write(&path, i.to_string()).unwrap();
            roll.push(serde_json::to_value(entry(&path).unwrap()).unwrap());
        }
        let photo = roll[0]["path"].as_str().unwrap().to_owned();
        let key = db.run("new", "", json!("isolated")).unwrap();
        let id = key.as_str().unwrap();
        let cmd = |op: &str, data: Value| db.run(op, id, data);
        cmd(
            "queue",
            json!({"frames":roll,"selection":photo,"picked":[photo]}),
        )
        .unwrap();
        let mut edit = json!({"schemaVersion":3,"params":{"exposureCompensationEV":1.25},"state":{"processed":{}},"geometry":{},"decode":{},"adjustments":{}});
        for row in &roll {
            cmd("edit", json!({"path":row["path"],"edit":edit})).unwrap();
        }
        let pair = dir.join("test.spektrapair");
        edit["params"]["pair"] = json!({"left":{"path":photo},"right":{"path":photo}});
        cmd("edit", json!({"path":pair,"edit":edit})).unwrap();
        let backup = cmd("backup", Value::Null).unwrap();
        let previous = db.0.join(format!("{}.fmbackup", backup.as_str().unwrap()));
        let good = fs::read(&previous).unwrap();
        let path = db.0.join(format!("{id}.json"));
        let mut doc: Value = serde_json::from_slice(&good).unwrap();
        doc["edits"].as_object_mut().unwrap().remove(&photo);
        let mut bad = serde_json::from_slice::<Value>(&good).unwrap();
        bad["selection"] = json!("not in the queue");
        for sample in [
            doc.to_string().into_bytes(),
            bad.to_string().into_bytes(),
            good[..10].to_vec(),
        ] {
            fs::write(&path, &sample).unwrap();
            for op in ["open", "backup", "copy", "queue", "edit"] {
                assert!(cmd(op, Value::Null).is_err())
            }
            assert_eq!(fs::read(&path).unwrap(), sample);
            assert_eq!(fs::read(&previous).unwrap(), good);
        }
        let restored = db
            .run("restore", backup.as_str().unwrap(), Value::Null)
            .unwrap();
        let restored = restored.as_str().unwrap();
        let moved = dir.join("renamed.tif");
        fs::rename(&photo, &moved).unwrap();
        db.run("relink", restored, json!({"from":photo,"to":moved}))
            .unwrap();
        let holes = db.run("load", restored, json!(pair)).unwrap();
        for k in ["left", "right"] {
            assert_eq!(holes["params"]["pair"][k]["path"], json!(moved));
        }
        let opened = db.run("open", restored, Value::Null).unwrap();
        assert_eq!(opened["frames"].as_array().unwrap().len(), 100);
        assert_eq!(opened["selection"], json!(moved));
        assert_eq!(
            db.run("load", restored, json!(moved)).unwrap()["params"]["exposureCompensationEV"],
            1.25
        );
        assert_eq!(fs::read(&moved).unwrap(), b"0");
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn legacy_long_key_and_damaged_record_are_not_silently_replaced() {
        let dir = std::env::temp_dir().join(format!("fm-long-{}", token()));
        fs::create_dir(&dir).unwrap();
        let p = dir.join(format!("{}.tif", "a".repeat(209)));
        let store = SidecarStore {
            dir: dir.join("edits"),
        };
        fs::write(&p, b"original").unwrap();
        let old = store.dir.join(key_with_limit(&p, usize::MAX));
        write_atomic(&old, br#"{"params":{"ev":1.25}}"#).unwrap();
        assert_eq!(store.checked(&p).unwrap().unwrap()["params"]["ev"], 1.25);
        fs::write(&old, b"{bad").unwrap();
        assert!(store.checked(&p).is_err());
        assert!(store.save(&p, &json!({"params":{}})).is_err());
        assert_eq!(fs::read(&old).unwrap(), b"{bad");
        let q = dir.join(format!("{}.tif", "z".repeat(234)));
        fs::copy(&p, &q).unwrap();
        store.save(&q, &json!({"params":{"ev":1}})).unwrap();
        assert_eq!(store.checked(&q).unwrap().unwrap()["params"]["ev"], 1);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn first_import_only_and_project_view() {
        let dir = std::env::temp_dir().join(format!("fm-seed-{}", token()));
        fs::create_dir(&dir).unwrap();
        let db = Projects(dir.join("Projects"));
        let p = dir.join("test.tif");
        fs::write(&p, b"isolated").unwrap();
        let store = SidecarStore {
            dir: dir.join("Sidecars"),
        };
        let edit = json!({"schemaVersion":3,"params":{"ev":1},"state":{"processed":{}},"decode":{},"geometry":{},"adjustments":{}});
        store.save(&p, &edit).unwrap();
        let id = db.run("new", "", json!("A")).unwrap();
        let call = |op: &str, v: Value| db.run(op, id.as_str().unwrap(), v);
        let seeds = call("legacy", json!([p])).unwrap();
        assert_eq!(seeds[p.to_str().unwrap()]["params"]["ev"], 1);
        let offline = dir.join("absent.tif");
        let plan = call("prepare_import", json!([offline, p])).unwrap();
        assert_eq!(plan["legacy"], seeds);
        assert_eq!(plan["rejected"].as_object().unwrap().len(), 1);
        assert!(plan["rejected"][offline.to_str().unwrap()].is_string());
        assert_eq!(call("open", Value::Null).unwrap()["frames"], json!([]));
        fs::write(&offline, b"available").unwrap();
        assert_eq!(call("prepare_import", json!([offline])).unwrap()["rejected"], json!({}));
        let mut queue = json!({"frames":[entry(&p).unwrap()],"selection":p,"picked":[p],"sort":"desc","filter":"processed","seeds":seeds});
        call("queue", queue.clone()).unwrap();
        assert_eq!(call("legacy", json!([p])).unwrap(), json!({}));
        queue["seeds"][p.to_str().unwrap()]["params"]["ev"] = json!(2);
        call("queue", queue.clone()).unwrap();
        assert_eq!(call("load", json!(p)).unwrap()["params"]["ev"], 1);
        let doc = call("open", Value::Null).unwrap();
        assert_eq!(doc["sort"], "desc");
        assert_eq!(doc["filter"], "processed");
        assert_eq!(doc["processed"], json!([p]));
        assert_eq!(db.run("list","",Value::Null).unwrap()[0]["edited"],json!(1));
        queue["filter"] = json!("invalid");
        assert!(call("queue", queue).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn same_header_and_length_do_not_make_an_original() {
        let dir = std::env::temp_dir().join(format!("fm-stamp-{}", token()));
        fs::create_dir(&dir).unwrap();
        let db = Projects(dir.join("project"));
        let p = dir.join("original.tif");
        let other = dir.join("unrelated.tif");
        let mut sample = vec![0u8; 131072];
        fs::write(&p, &sample).unwrap();
        let id = db.run("new", "", json!("A")).unwrap();
        let call = |op: &str, v: Value| db.run(op, id.as_str().unwrap(), v);
        call(
            "queue",
            json!({"frames":[entry(&p).unwrap()],"selection":p,"picked":[p]}),
        )
        .unwrap();
        sample[120000] = 1;
        fs::write(&other, &sample).unwrap();
        fs::write(&p, &sample).unwrap();
        let manifest = db.0.join(format!("{}.json", id.as_str().unwrap()));
        let before = fs::read(&manifest).unwrap();
        let load = call("load", json!(p));
        fs::remove_file(&p).unwrap();
        let linked = call("relink", json!({"from":p,"to":other}));
        let unchanged = fs::read(&manifest).unwrap() == before;
        fs::remove_dir_all(dir).unwrap();
        assert!(load.is_err() && linked.is_err() && unchanged);
    }
    #[test]
    fn registered_edits_survive_removal_and_restore() {
        let dir = std::env::temp_dir().join(format!("fm-proj-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let path = dir.join(format!("{}.tif", "长".repeat(78)));
        let p = path.to_str().unwrap();
        fs::write(&path, b"ab").unwrap();
        assert!(sidecar_key(&path).len() <= 255);
        let db = Projects(dir.join("projects"));
        let call = |op: &str, id: &str, data: Value| db.run(op, id, data);
        let create = || {
            call("new", "", json!("A"))
                .unwrap()
                .as_str()
                .unwrap()
                .to_owned()
        };
        let a = create();
        let b = create();
        let frame = json!({"path":p,"name":"test","size":2,"mtime_ms":0});
        let roll = json!({"frames":[frame],"picked":[p],"selection":p});
        for (id, ev) in [(&a, 1.25), (&b, -1.25)] {
            call("queue", id, roll.clone()).unwrap();
            call("edit",id,json!({"path":p,"edit":{"schemaVersion":3,"params":{"ev":ev},"state":{"processed":{}},"decode":{},"geometry":{},"adjustments":{}}})).unwrap();
        }
        assert!(call(
            "queue",
            &a,
            json!({"frames":[],"picked":[p],"selection":null})
        )
        .is_err());
        call(
            "queue",
            &a,
            json!({"frames":[],"picked":[],"selection":null}),
        )
        .unwrap();
        let backup = call("backup", &a, Value::Null).unwrap();
        let id = call("restore", backup.as_str().unwrap(), Value::Null).unwrap();
        let c = id.as_str().unwrap();
        assert_ne!(c, a);
        assert_eq!(call("open", c, Value::Null).unwrap()["frames"], json!([]));
        call("queue", c, roll).unwrap();
        for (id, ev) in [(c, 1.25), (&b, -1.25)] {
            assert_eq!(call("load", id, json!(p)).unwrap()["params"]["ev"], ev);
        }
        let manifest = db.0.join(format!("{c}.json"));
        let raw = fs::read(&manifest).unwrap();
        for bad in [
            json!(null),
            json!({}),
            json!({"schemaVersion":4,"params":{}}),
        ] {
            let mut doc: Value = serde_json::from_slice(&raw).unwrap();
            doc["edits"][p] = bad;
            let bytes = serde_json::to_vec(&doc).unwrap();
            fs::write(&manifest, &bytes).unwrap();
            assert!(call("open", c, Value::Null).is_err());
            assert!(call("backup", c, Value::Null).is_err());
            assert_eq!(fs::read(&manifest).unwrap(), bytes);
        }
        fs::write(&manifest, raw).unwrap();
        fs::write(&path, b"cd").unwrap();
        assert!(call("load", c, json!(p)).is_err());
        fs::remove_file(&path).unwrap();
        assert_eq!(call("open", c, Value::Null).unwrap()["offline"], json!([p]));
        fs::create_dir(dir.join("fake.jpg")).unwrap();
        assert!(list_images(&dir).unwrap().is_empty());
        fs::remove_dir_all(dir).unwrap();
    }
}

use std::{collections::HashSet, io::Read};
pub struct Projects(pub PathBuf);
type Reply = Result<Value, String>;

fn token() -> String {
    use std::sync::atomic::{AtomicUsize, Ordering};
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    format!(
        "{:032x}{:08x}{:08x}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos(),
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    )
}
pub fn fingerprint(path: &str) -> Reply {
    let p = Path::new(path);
    if !is_image(p) || !p.is_file() {
        return Err(format!("Unavailable photo: {path}"));
    }
    use std::io::{Seek, SeekFrom};
    const BLOCK: u64 = 65536;
    let mut file = fs::File::open(p).map_err(|e| e.to_string())?;
    let info = file.metadata().map_err(|e| e.to_string())?;
    let len = info.len();
    let mut bytes = vec![0u8; len.min(BLOCK) as usize];
    file.read_exact(&mut bytes).map_err(|e| e.to_string())?;
    let mut id = identity(p);
    // Keep the original prefix readable. Also sample the middle and end
    // so common TIFF headers cannot be mistaken for an entire photograph.
    let mut digest = Sha256::new();
    digest.update(&bytes);
    if len > BLOCK {
        let mut block = vec![0u8; BLOCK as usize];
        for offset in [(len - BLOCK) / 2, len - BLOCK] {
            file.seek(SeekFrom::Start(offset))
                .and_then(|_| file.read_exact(&mut block))
                .map_err(|e| e.to_string())?;
            digest.update(&block);
        }
    }
    id["sample"] = json!(format!("{:x}", digest.finalize()));
    if id["size"] != len || info.modified().ok() != file.metadata().and_then(|m| m.modified()).ok()
    {
        return Err("Photo changed while reading".into());
    }
    id["modified"] = json!(fs::metadata(p)
        .and_then(|m| m.modified())
        .map(|t| format!("{:?}", t))
        .map_err(|e| e.to_string())?);
    id["header"] = json!(format!("{:x}", Sha256::digest(bytes)));
    Ok(id)
}
fn verify(old: &Value, now: &Value) -> bool {
    old["header"] == now["header"]
        && old["size"] == now["size"]
        && old["modified"] == now["modified"]
        && old.get("sample").is_none_or(|v| *v == now["sample"])
        && (old.get("inode").is_none() || source_matches(old, now))
}
fn pair(p: &str) -> bool {
    p.ends_with(".spektrapair")
}
fn text(x: &Value) -> Result<&str, String> {
    x.as_str()
        .filter(|v| !v.is_empty())
        .ok_or_else(|| "Invalid project text".into())
}
fn validate(doc: &Value) -> Result<(), String> {
    if doc["version"] != 1 || !doc["sources"].is_object() || !doc["edits"].is_object() {
        return Err("Invalid project structure".into());
    }
    text(&doc["title"])?;
    for (field, allowed) in [
        ("sort", ["asc", "desc", "manual"]),
        ("filter", ["all", "pending", "processed"]),
    ] {
        if let Some(v) = doc.get(field) {
            if !allowed.contains(&text(v)?) {
                return Err("Invalid project view".into());
            }
        }
    }
    let mut members = HashSet::new();
    let mut keys = HashSet::new();
    for f in doc["frames"].as_array().ok_or("Missing queue")? {
        let p = text(&f["path"])?;
        if !members.insert(p)
            || !keys.insert(p.replace('/', "\\").to_lowercase())
            || !f["name"].is_string()
            || !f["size"].is_u64()
            || !f["mtime_ms"].is_number()
            || (if pair(p) {
                !doc["edits"][p]["params"]["pair"].is_object()
            } else {
                !doc["sources"][p].is_object()
            })
        {
            return Err(format!("Invalid project member: {p}"));
        }
    }
    let mut picked = HashSet::new();
    for v in doc["picked"].as_array().ok_or("Missing selection")? {
        let p = text(v)?;
        if !members.contains(p) || !picked.insert(p) {
            return Err("Invalid selection".into());
        }
    }
    if !doc["selection"].is_null() && !picked.contains(text(&doc["selection"])?) {
        return Err("Invalid current photo".into());
    }
    if let Some(cover)=doc.get("cover").and_then(Value::as_str) {
        if !members.contains(cover) || pair(cover) { return Err("Invalid project cover".into()); }
    }
    let edits = doc["edits"].as_object().unwrap();
    if doc["recorded"] != json!(edits.keys().collect::<Vec<_>>()) {
        return Err("Missing registered edit".into());
    }
    for (p, e) in edits {
        if !valid_edit(e)
            || e["schemaVersion"] != 3
            || !e["decode"].is_object()
            || !e["adjustments"].is_object()
            || !e["geometry"].is_object()
            || !["processed", "unprocessed", "stale"]
                .iter()
                .any(|k| e["state"][k].is_object())
            || pair(p) != e["params"]["pair"].is_object()
            || (!pair(p) && !doc["sources"][p].is_object())
        {
            return Err(format!("Invalid edit: {p}"));
        }
        if pair(p) {
            let mut n = 0;
            for key in ["left", "right"] {
                let hole = &e["params"]["pair"][key];
                if !hole.is_null() {
                    n += 1;
                    if !doc["sources"][text(&hole["path"])?].is_object() {
                        return Err("Missing half-frame source".into());
                    }
                }
            }
            if n == 0 {
                return Err("Empty half-frame".into());
            }
        }
    }
    for (p, s) in doc["sources"].as_object().unwrap() {
        if let Some(k)=s.get("initial"){
            let t=&doc["templates"][text(k)?];
            if !valid_edit(t)||t["schemaVersion"]!=3||!t["state"]["unprocessed"].is_object()
                ||!t["adjustments"].is_object()||!t["decode"].is_object()||!t["geometry"].is_object()||t["params"]["pair"].is_object(){
                return Err("Invalid import defaults".into())
            }
        }
        if !is_image(Path::new(p))
            || !s["size"].is_u64()
            || text(&s["header"])?.len() != 64
            || !s["modified"].is_string()
            || (s.get("sample").is_some() && text(&s["sample"])?.len() != 64)
        {
            return Err("Missing source identity".into());
        }
    }
    Ok(())
}
fn check(doc: &mut Value, p: &str, add: bool) -> Result<(), String> {
    if pair(p) {
        return Ok(());
    }
    let old = &doc["sources"][p];
    if !old.is_null() && !Path::new(p).try_exists().map_err(|e| e.to_string())? {
        return Ok(());
    }
    let now = fingerprint(p)?;
    if old.is_null() && add {
        doc["sources"][p] = now;
    } else if !verify(old, &now) {
        return Err(format!("Different source: {p}"));
    }
    Ok(())
}
fn read_doc(path: &Path) -> Reply {
    let doc: Value = serde_json::from_slice(&fs::read(path).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())?;
    validate(&doc)?;
    Ok(doc)
}
fn verify_sources(doc: &mut Value) -> Result<(), String> {
    for p in doc["sources"]
        .as_object()
        .unwrap()
        .keys()
        .cloned()
        .collect::<Vec<_>>()
    {
        check(doc, &p, false)?
    }
    Ok(())
}
fn relink_source(doc: &mut Value, from: &str, to: &str) -> Result<(), String> {
    let now = fingerprint(to)?;
    let old = &doc["sources"][from];
    if !doc["sources"][to].is_null()
        || old["header"] != now["header"]
        || old["size"] != now["size"]
        || (if old.get("sample").is_some() {
            old["sample"] != now["sample"]
        } else {
            !verify(old, &now)
        })
    {
        return Err("Conflicting source or fingerprint".into());
    }
    let replacement = serde_json::to_value(entry(Path::new(to)).ok_or("Photo unavailable")?)
        .map_err(|e| e.to_string())?;
    let initial=old.get("initial").cloned();
    doc["sources"].as_object_mut().unwrap().remove(from);
    doc["sources"][to] = now;
    if let Some(k)=initial{doc["sources"][to]["initial"]=k}
    let edits = doc["edits"].as_object_mut().unwrap();
    if let Some(mut e) = edits.remove(from) {
        e["source"] = identity(Path::new(to));
        edits.insert(to.to_owned(), e);
    }
    for e in edits.values_mut() {
        if e["params"]["doubleExposure"]["path"] == from {
            e["params"]["doubleExposure"]["path"] = json!(to);
        }
        for k in ["left", "right"] {
            if e["params"]["pair"][k]["path"] == from {
                e["params"]["pair"][k]["path"] = json!(to)
            }
        }
    }
    doc["recorded"] = json!(edits.keys().collect::<Vec<_>>());
    for f in doc["frames"].as_array_mut().unwrap() {
        if f["path"] == from {
            *f = replacement.clone();
        }
    }
    for p in doc["picked"].as_array_mut().unwrap() {
        if p == from {
            *p = json!(to)
        }
    }
    if doc["selection"] == from {
        doc["selection"] = json!(to)
    }
    if doc["lastEdited"]==from {doc["lastEdited"]=json!(to)}
    if doc["cover"] == from {
        doc["cover"] = json!(to);
    }
    Ok(())
}

// A set is a single immutable snapshot under the same lock as edits.
// Validate the entire batch before making any new project visible.
fn archive_docs(file:&Path)->Result<Vec<Value>,String>{
    let mut set:Value=serde_json::from_slice(&fs::read(file).map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
    if set["version"]!=1{return Err("Unknown archive version".into())}
    let docs=set["projects"].as_array_mut().filter(|v|!v.is_empty()).ok_or("Empty archive")?;
    for doc in docs.iter(){validate(doc)?}
    Ok(std::mem::take(docs))
}
fn publish_copies(copies:Vec<(PathBuf,Vec<u8>)>)->Result<(),String>{
    let mut published=Vec::new();
    for (dst,bytes) in copies {
        let result=(||{
            if dst.try_exists().map_err(|e|e.to_string())? {return Err(String::from("Project ID collision"))}
            write_atomic(&dst,&bytes)
        })();
        if let Err(e)=result{
            for p in published {fs::remove_file(p).map_err(|err|format!("{e}. Rollback: {err}"))?;}
            return Err(e)
        }
        published.push(dst);
    }
    Ok(())
}
fn project_cover(doc:&Value)->Value{
    let member=|path:&Value|doc["frames"].as_array().unwrap().iter().any(|f| f["path"]==*path);
    for v in [&doc["cover"],&doc["lastEdited"]]{
        if v.as_str().is_some_and(|p|!pair(p))&&member(v){return v.clone()}
    }
    first_cover(doc)
}
fn first_cover(doc:&Value)->Value{
    if let Some(path)=doc["cover"].as_str(){
        if !pair(path)&&doc["frames"].as_array().unwrap().iter().any(|f|f["path"]==path){return json!(path)}
    }
    doc["frames"].as_array().unwrap().iter().find(|f|f["path"].as_str().is_some_and(|s|!pair(s))).map(|f|f["path"].clone()).unwrap_or_default()
}
impl Projects {
    // An automatic archive is owned by exactly one project and one generated name.
    // Renamed files, manual copies and damaged archives are never pruning candidates.
    fn rotate(&self, id: &str, newest: &str, keep: usize) -> Result<(), String> {
        let mut older = vec![];
        for item in fs::read_dir(&self.0).map_err(|e| e.to_string())? {
            let entry = item.map_err(|e| e.to_string())?;
            let path = entry.path();
            if path.extension().and_then(|s| s.to_str()) != Some("fmbackup")
                || !entry.file_type().map_err(|e| e.to_string())?.is_file()
            {
                continue;
            }
            let Some(k) = path.file_stem().and_then(|s| s.to_str()) else {
                continue;
            };
            if k.len() != 48 || !k.bytes().all(|v| v.is_ascii_hexdigit()) || k >= newest {
                continue;
            }
            let Ok(doc) = read_doc(&path) else { continue };
            if doc["automatic"]["project"] == id && doc["automatic"]["key"] == k {
                older.push(path);
            }
        }
        older.sort();
        for path in older.into_iter().rev().skip(keep - 1) {
            let candidate = read_doc(&path)?;
            if candidate["automatic"]["project"] == id
                && candidate["automatic"]["key"].as_str()
                    == path.file_stem().and_then(|s| s.to_str())
            {
                fs::remove_file(path).map_err(|e| format!("Backup saved; pruning failed: {e}"))?;
            }
        }
        Ok(())
    }

    fn automatic(&self, id: &str, data: &Value, mut doc: Value) -> Reply {
        let keep = match data.as_u64() {
            Some(0) => return Ok(Value::Null),
            Some(n @ (1 | 3 | 5 | 10 | 30)) => n as usize,
            _ => return Err("Invalid retention count".into()),
        };
        let key = token();
        let trial = self.0.join(format!("{key}.fmtrial"));
        let dst = self.0.join(format!("{key}.fmbackup"));
        if dst.try_exists().map_err(|e| e.to_string())?
            || trial.try_exists().map_err(|e| e.to_string())?
        {
            return Err("Duplicate backup ID".into());
        }
        doc["automatic"] = json!({"project":id,"key":key});
        let bytes = serde_json::to_vec(&doc).map_err(|e| e.to_string())?;
        write_atomic(&trial, &bytes)?;
        let publish = (|| -> Result<(), String> {
            let mut restored = read_doc(&trial)?;
            if fs::read(&trial).map_err(|e| e.to_string())? != bytes {
                return Err("Backup verification failed".into());
            }
            verify_sources(&mut restored)?;
            restored.as_object_mut().unwrap().remove("automatic");
            validate(&restored)?;
            fs::rename(&trial, &dst).map_err(|e| e.to_string())
        })();
        if let Err(e) = publish {
            let _ = fs::remove_file(trial);
            return Err(e);
        }
        self.rotate(id, &key, keep)?;
        Ok(json!(key))
    }

    // Only archived project records are eligible. No caller-supplied path,
    // live project, backup, or original photograph is a recycle target.
    #[cfg(any(test, windows))]
    pub fn removed_record(&self, id: &str) -> Result<PathBuf,String> {
        if id.len()!=48 || !id.bytes().all(|b|b.is_ascii_hexdigit()) {
            return Err("Bad project ID".into());
        }
        let target = self.0.join(format!("{id}.fmremoved"));
        for path in [&self.0, &target] {
            let m = fs::symlink_metadata(path).map_err(|e|e.to_string())?;
            if m.file_type().is_symlink() || (path==&target && !m.is_file()) {
                return Err("Unexpected project path".into());
            }
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                if m.file_attributes() & windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                    return Err("Linked project path".into());
                }
            }
        }
        if target.with_extension("json").try_exists().map_err(|e|e.to_string())? {
            return Err("Conflicting active project".into());
        }
        read_doc(&target)?;
        Ok(target)
    }

    pub fn run(&self, op: &str, id: &str, data: Value) -> Reply {
        // A read-only capacity check must not turn a missing store into
        // an apparently empty library. read_dir below reports the actual error.
        if op != "usage" {
            fs::create_dir_all(&self.0).map_err(|e| e.to_string())?;
        }
        if op == "audit" {
            // Explicit, read-only audit. Opening the home screen stays cheap.
            let mut results=Vec::new();
            for item in fs::read_dir(&self.0).map_err(|e|e.to_string())? {
                let path=item.map_err(|e|e.to_string())?.path();
                if path.extension().and_then(|s|s.to_str())!=Some("json"){continue}
                let id=path.file_stem().unwrap().to_string_lossy();
                let doc=match read_doc(&path){
                    Ok(d)=>d,
                    Err(e)=>{results.push(json!({"id":id,"error":e}));continue}
                };
                let mut offline=Vec::new();
                let mut changed=Vec::new();
                let mut unreadable=Vec::new();
                for (name,old) in doc["sources"].as_object().unwrap(){
                    match Path::new(name).try_exists(){
                        Ok(false)=>offline.push(name),
                        Ok(true)=>match fingerprint(name){
                            Ok(now) if verify(old,&now)=>(),
                            Ok(_)=>changed.push(name),
                            Err(_)=>unreadable.push(name),
                        },
                        Err(_)=>unreadable.push(name),
                    }
                }
                results.push(json!({"id":id,"title":doc["title"],"offline":offline,"changed":changed,"unreadable":unreadable}));
            }
            return Ok(json!(results))
        }
        if op == "list" {
            let mut list = vec![];
            for item in fs::read_dir(&self.0).map_err(|e| e.to_string())? {
                let p = item.map_err(|e| e.to_string())?.path();
                if !matches!(
                    p.extension().and_then(|s| s.to_str()),
                    Some("json" | "fmbackup" | "fmset" | "fmremoved")
                ) {
                    continue;
                }
                let group=p.extension().unwrap()=="fmset";
                let removed=p.extension().unwrap()=="fmremoved";
                let backup = group || p.extension().unwrap() == "fmbackup";
                let row = if group {match archive_docs(&p){
                    Ok(docs)=>json!({"title":"","count":docs.len()}),
                    Err(e)=>json!({"error":e}),
                }} else {match read_doc(&p) {
                    Ok(doc) => {
                        let frames=doc["frames"].as_array().unwrap();
                        let edited=frames.iter().filter(|f| f["path"].as_str()
                            .is_some_and(|path|doc["edits"][path]["state"]["processed"].is_object())).count();
                        json!({"title":doc["title"],"cover":project_cover(&doc),"firstCover":first_cover(&doc),"count":frames.len(),"edited":edited})
                    }
                    Err(e) => json!({"error":e}),
                }};
                let mut row = row;
                row["id"] = json!(p.file_stem().unwrap().to_string_lossy());
                row["backup"] = json!(backup); row["group"]=json!(group); row["removed"]=json!(removed);
                row["created"] = json!(p.metadata().ok().and_then(|m|m.created().ok())
                    .and_then(|t|t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d|d.as_millis()));
                row["modified"] = json!(p
                    .metadata()
                    .ok()
                    .and_then(|m| m.modified().ok())
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_millis()));
                list.push(row);
            }
            list.sort_by_key(|v| std::cmp::Reverse(v["modified"].as_u64()));
            return Ok(json!(list));
        }
        if op=="usage"{
            let mut sizes=json!({"projects":0,"backups":0,"removed":0});
            for item in fs::read_dir(&self.0).map_err(|e|e.to_string())?{
                let item=item.map_err(|e|e.to_string())?;
                let kind=match item.path().extension().and_then(|e|e.to_str()){
                    Some("json")=>"projects",
                    Some("fmbackup"|"fmset")=>"backups",
                    Some("fmremoved")=>"removed",
                    _=>continue
                };
                let meta=item.metadata().map_err(|e|e.to_string())?;
                if !meta.is_file(){return Err("Unexpected project entry".into())}
                sizes[kind]=json!(sizes[kind].as_u64().unwrap()+meta.len());
            }
            sizes["path"]=json!(self.0);
            return Ok(sizes)
        }
        if op=="backup_all" {
            let mut docs=Vec::new();
            for item in fs::read_dir(&self.0).map_err(|e|e.to_string())?{
                let p=item.map_err(|e|e.to_string())?.path();
                if p.extension().and_then(|e|e.to_str())!=Some("json"){continue}
                let mut doc=read_doc(&p)?;
                verify_sources(&mut doc)?;
                docs.push(doc);
            }
            if docs.is_empty(){return Err("No projects".into())}
            let key=token();
            let dst=self.0.join(format!("{key}.fmset"));
            let bytes=serde_json::to_vec(&json!({"version":1,"projects":docs})).map_err(|e|e.to_string())?;
            publish_copies(vec![(dst,bytes)])?;
            return Ok(json!(key))
        }
        if op != "new" && (id.len() != 48 || !id.bytes().all(|b| b.is_ascii_hexdigit())) {
            return Err("Bad project ID".into());
        }
        let path = self.0.join(format!("{id}.json"));
        if op=="restore_all" {
            let docs=archive_docs(&path.with_extension("fmset"))?;
            let mut batch=Vec::new();
            let mut ids=Vec::new();
            for mut doc in docs{
                verify_sources(&mut doc)?;
                let key=token();
                batch.push((self.0.join(format!("{key}.json")),serde_json::to_vec(&doc).map_err(|e|e.to_string())?));
                ids.push(key);
            }
            publish_copies(batch)?;
            return Ok(json!(ids))
        }
        if op=="archive"||op=="unarchive"{
            let removed=path.with_extension("fmremoved");
            let (from,to)=if op=="archive"{(&path,&removed)}else{(&removed,&path)};
            read_doc(from)?;
            if to.try_exists().map_err(|e|e.to_string())?{return Err("Conflicting project".into())}
            fs::rename(from,to).map_err(|e|e.to_string())?;
            return Ok(json!(id))
        }
        let mut doc = match op {
            "new" => {
                json!({"version":1,"title":text(&data)?,"frames":[],"picked":[],"selection":null,"recorded":[],"edits":{},"sources":{}})
            }
            "restore" => read_doc(&self.0.join(format!("{id}.fmbackup")))?,
            _ => read_doc(&path)?,
        };
        match op {
            "auto_backup" => return self.automatic(id, &data, doc),
            "new" | "restore" | "copy" | "backup" => {
                if op == "backup" || op == "restore" {
                    verify_sources(&mut doc)?;
                    doc.as_object_mut().unwrap().remove("automatic");
                }
                let key = token();
                let dst = self.0.join(format!(
                    "{key}.{}",
                    if op == "backup" { "fmbackup" } else { "json" }
                ));
                if dst.try_exists().map_err(|e| e.to_string())? {
                    return Err("Duplicate project ID".into());
                }
                let bytes = serde_json::to_vec(&doc).map_err(|e| e.to_string())?;
                validate(&serde_json::from_slice(&bytes).map_err(|e| e.to_string())?)?;
                write_atomic(&dst, &bytes)?;
                return Ok(json!(key));
            }
            "legacy" | "prepare_import" => {
                let mut rows = json!({});
                let mut rejected = json!({});
                let store = SidecarStore {
                    dir: self.0.with_file_name("Sidecars"),
                };
                for file in data.as_array().ok_or("Missing files")? {
                    let p = text(file)?;
                    // Check the sharing mode now, before one unreadable new file
                    // aborts the queue transaction for all its readable neighbours.
                    // The transaction still verifies every admitted fingerprint.
                    if op == "prepare_import" && !pair(p) {
                        if let Err(error) = fs::File::open(p) {
                            rejected[p] = json!(error.to_string());
                            continue;
                        }
                    }
                    if doc["sources"][p].is_null()
                        && is_image(Path::new(p))
                        && Path::new(p).is_file()
                    {
                        if let Some(edit) = store.checked(Path::new(p))? {
                            rows[p] = edit;
                        }
                    }
                }
                if op == "prepare_import" {
                    return Ok(json!({"legacy":rows, "rejected":rejected}));
                }
                return Ok(rows);
            }
            "summaries" => {
                let mut rows = json!({});
                for p in data.as_array().ok_or("Invalid queue")? {
                    let k = text(p)?;
                    let e = &doc["edits"][k];
                    if !e.is_null() {
                        rows[k] = json!({"geometry":e["geometry"],"state":e["state"]});
                    }
                }
                return Ok(rows);
            }
            "rename" => {
                doc["title"] = json!(text(&data)?);
            }
            "open" => {
                let mut offline = vec![];
                for f in doc["frames"].as_array().unwrap().clone() {
                    let p = text(&f["path"])?;
                    check(&mut doc, p, false)?;
                    if !pair(p) && !Path::new(p).is_file() {
                        offline.push(p.to_string())
                    }
                }
                // Include missing source photos even if only a half-frame refers to them.
                for p in doc["sources"].as_object().unwrap().keys() {
                    if !offline.contains(p)
                        && !Path::new(p).try_exists().map_err(|e| e.to_string())?
                    {
                        offline.push(p.clone())
                    }
                }
                doc["processed"] = json!(doc["frames"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .filter_map(|f| {
                        let p = f["path"].as_str()?;
                        doc["edits"][p]["state"]["processed"]
                            .is_object()
                            .then_some(p)
                    })
                    .collect::<Vec<_>>());
                doc["offline"] = json!(offline);
                doc.as_object_mut().unwrap().remove("edits");
                doc.as_object_mut().unwrap().remove("sources");
                return Ok(doc);
            }
            "queue" => {
                let mut templates=json!({});
                for kind in ["rgb","raw"] {
                    let template=&data["initial"][kind];
                    if template.is_object() {
                        let key=format!("{:x}",Sha256::digest(template.to_string().as_bytes()));
                        doc["templates"][&key]=template.clone();
                        templates[kind]=json!(key);
                    }
                }
                for f in data["frames"].as_array().ok_or("Missing frames")? {
                    let p = text(&f["path"])?;
                    if doc["sources"][p].is_null() {
                        check(&mut doc, p, true).map_err(|e| format!("{p}: {e}"))?;
                        if !pair(p) && !data["seeds"][p].is_null() {
                            doc["edits"][p] = data["seeds"][p].clone();
                        }else if !pair(p){
                            if let Some(kind)=data["initial"]["kinds"][p].as_str(){
                                doc["sources"][p]["initial"]=templates[kind].clone();
                            }
                        }
                    }
                }
                doc["recorded"] =
                    json!(doc["edits"].as_object().unwrap().keys().collect::<Vec<_>>());
                for field in ["sort", "filter"] {
                    if let Some(value) = data.get(field) {
                        doc[field] = value.clone()
                    }
                }
                // Opening a restored, offline roll must not erase the saved cursor.
                let retained=|p:&Value| data["frames"].as_array().unwrap().iter().any(|f| f["path"]==*p);
                if !retained(&doc["cover"]) { doc.as_object_mut().unwrap().remove("cover"); }
                let missing=doc["selection"].as_str().is_some_and(|p| !pair(p) && !Path::new(p).is_file());
                if !missing || !retained(&doc["selection"]) {
                    doc["picked"]=data["picked"].clone();
                    doc["selection"]=data["selection"].clone();
                } else {
                    doc["picked"].as_array_mut().unwrap().retain(retained);
                }
                doc["frames"]=data["frames"].clone();
            }
            "load" | "edit" => {
                let p = text(if op == "load" { &data } else { &data["path"] })?;
                if op == "load" && !pair(p) && doc["sources"][p].is_null() {
                    return Ok(Value::Null);
                }
                check(&mut doc, p, false)?;
                let e = if op == "load" {
                    match doc["sources"][p]["initial"].as_str() {
                        Some(key) if doc["edits"][p].is_null()=>doc["templates"][key].clone(),
                        _=>doc["edits"][p].clone()
                    }
                } else {
                    data["edit"].clone()
                };
                if pair(p) {
                    for k in ["left", "right"] {
                        if let Some(src) = e["params"]["pair"][k]["path"].as_str() {
                            check(&mut doc, src, op == "edit")?
                        }
                    }
                }
                if op == "load" {
                    return Ok(e);
                }
                if !pair(p) && data["userEdit"]==true {doc["lastEdited"]=json!(p)}
                doc["edits"][p] = e;
                doc["recorded"] =
                    json!(doc["edits"].as_object().unwrap().keys().collect::<Vec<_>>());
            }
            "cover" => {
                let cover = text(&data)?;
                if pair(cover) || !doc["frames"].as_array().unwrap().iter().any(|f| f["path"]==cover) {
                    return Err("Choose a project photo".into());
                }
                check(&mut doc,cover,false)?;
                doc["cover"]=data;
            }
            "relink" => {
                relink_source(&mut doc,text(&data["from"])?,text(&data["to"])?)?;
            }
            "relink_folder" => {
                // Resolve only missing, uniquely named members. The recorded fingerprint
                // must still match. The full set is written in one atomic replacement.
                let folder=Path::new(text(&data)?);
                if !folder.is_dir() {return Err("Folder unavailable".into())}
                let mut names=std::collections::HashMap::new();
                for from in doc["sources"].as_object().unwrap().keys() {
                    let path=Path::new(from);
                    if path.try_exists().map_err(|e| e.to_string())? {continue}
                    if let Some(name)=path.file_name().and_then(|s|s.to_str()) {
                        names.entry(name.to_lowercase()).and_modify(|v| *v=None)
                            .or_insert_with(||Some(from.clone()));
                    }
                }
                let mut linked=0;
                for entry in list_images(folder)? {
                    let Some(Some(from))=names.get(&entry.name.to_lowercase()) else {continue};
                    if fs::symlink_metadata(&entry.path).map_err(|e|e.to_string())?.file_type().is_symlink(){continue}
                    if relink_source(&mut doc,from,&entry.path).is_ok() {linked+=1}
                }
                if linked>0 {
                    validate(&doc)?;
                    write_atomic(&path,&serde_json::to_vec(&doc).map_err(|e|e.to_string())?)?;
                }
                return Ok(json!({"linked":linked}));
            }
            _ => return Err("Unknown project operation".into()),
        }
        validate(&doc)?;
        write_atomic(&path, &serde_json::to_vec(&doc).map_err(|e| e.to_string())?)?;
        Ok(json!(path.display().to_string()))
    }
}
