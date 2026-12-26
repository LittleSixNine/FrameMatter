//! The file system the webview may touch, as narrow commands rather than the
//! fs plugin's general access: list a folder's photographs, and read and write
//! a frame's sidecar in the app's own store.
//!
//! Sidecars (ARCHITECTURE.md §7.6, AGENTS.md trap 35) live in
//! `<app data>/Sidecars/<file>-<sha256(path)[:16]>.spektra.json`, never beside
//! the photograph. The JSON is the macOS `Sidecar` shape; the webview owns its
//! contents and this module owns where it goes. A sidecar carries `source`
//! (path, size, inode, volume) so a moved file is recognised; the old
//! `<image>.spektra.json` beside the photo is copied on first read.

use std::fs;
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

#[path="projects.rs"]
pub mod projects;

pub const IMAGE_EXTENSIONS: &[&str] = &[
    // RAW (LibRaw)
    "3fr", "ari", "arw", "bay", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "iiq", "k25", "kdc", "mef",
    "mos", "mrw", "nef", "nrw", "orf", "pef", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw", "x3f",
    // rasters
    "tif", "tiff", "jpg", "jpeg", "png",
];

pub fn is_image(p: &Path) -> bool {
    p.extension()
        .and_then(|e| e.to_str())
        .map(|e| IMAGE_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

#[derive(Serialize)]
pub struct Entry {
    pub path: String,
    pub name: String,
    pub size: u64,
    pub mtime_ms: f64,
}

fn entry(p: &Path) -> Option<Entry> {
    let md = fs::metadata(p).ok()?;
    let mtime_ms = md
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs_f64() * 1000.0)
        .unwrap_or(0.0);
    Some(Entry {
        path: p.display().to_string(),
        name: p.file_name()?.to_string_lossy().into_owned(),
        size: md.len(),
        mtime_ms,
    })
}

/// The photographs directly in `dir`, by name (case-insensitive, natural
/// enough for camera numbering). Hidden files are skipped.
pub fn list_tree(dir:&Path,recursive:bool)->Result<Vec<Entry>,String>{
    let mut rows=list_images(dir)?;
    if recursive{
        let mut pending=vec![dir.to_owned()];
        while let Some(parent)=pending.pop(){
            for e in fs::read_dir(&parent).map_err(|e|e.to_string())?{
                let e=e.map_err(|e|e.to_string())?;
                if !e.file_type().map_err(|e|e.to_string())?.is_dir()||e.file_name().to_string_lossy().starts_with('.') {continue}
                #[cfg(windows)] {
                    use std::os::windows::fs::MetadataExt;
                    if e.metadata().map_err(|e|e.to_string())?.file_attributes() & (2|0x400)!=0{continue}
                }
                let folder=e.path();
                if folder.extension().and_then(|e|e.to_str()).is_some_and(|ext|
                    matches!(ext.to_ascii_lowercase().as_str(),"app"|"photoslibrary"|"photolibrary"|"bundle"|"framework"|"package")){continue}
                rows.extend(list_images(&folder)?);
                pending.push(folder);
            }
        }
    }
    Ok(rows)
}

pub fn list_images(dir: &Path) -> Result<Vec<Entry>, String> {
    let rd = fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let mut out: Vec<Entry> = rd
        .filter_map(Result::ok)
        // Explorer can hide an ordinary filename via FILE_ATTRIBUTE_HIDDEN.
        // Explicitly opened files still pass through expand().
        .filter(|entry| {
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                return entry.metadata().map(|m| m.file_attributes() & 2 == 0).unwrap_or(false);
            }
            #[cfg(not(windows))]
            { let _ = entry; true }
        })
        .map(|d| d.path())
        .filter(|p| p.is_file() && is_image(p))
        .filter(|p| !p.file_name().map(|n| n.to_string_lossy().starts_with('.')).unwrap_or(true))
        .filter_map(|p| entry(&p))
        .collect();
    out.sort_by_key(|e| e.name.to_lowercase());
    Ok(out)
}

/// Dropped or argv paths → photographs: files kept if they are images, a
/// directory expanded one level.
pub fn expand(paths: &[String]) -> Vec<Entry> {
    let mut out = Vec::new();
    for p in paths {
        let path = PathBuf::from(p);
        if path.is_dir() {
            if let Ok(mut v) = list_images(&path) {
                out.append(&mut v);
            }
        } else if path.is_file() && is_image(&path) {
            if let Some(e) = entry(&path) {
                out.push(e);
            }
        }
    }
    out
}

/// The path the sidecar key hashes: absolute, `.`/`..` resolved, without
/// following symlinks (as `URL.standardizedFileURL` does on macOS).
pub fn standardized(p: &Path) -> PathBuf {
    let abs = if p.is_absolute() {
        p.to_path_buf()
    } else {
        std::env::current_dir().map(|d| d.join(p)).unwrap_or_else(|_| p.to_path_buf())
    };
    let mut out = PathBuf::new();
    for c in abs.components() {
        match c {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                out.pop();
            }
            other => out.push(other),
        }
    }
    out
}

pub fn sidecar_key(image: &Path) -> String { key_with_limit(image,192) }

fn existing_key(dir:&Path,image:&Path)->PathBuf{
    let short=dir.join(sidecar_key(image));
    if short.exists(){return short}
    let legacy=dir.join(key_with_limit(image,usize::MAX));
    if legacy!=short && legacy.is_file(){return legacy}
    short
}

fn key_with_limit(image:&Path,limit:usize)->String{
    let path = standardized(image);
    let digest = Sha256::digest(path.to_string_lossy().as_bytes());
    let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    let mut name = image.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    while name.len()>limit {name.pop();}
    format!("{name}-{}.spektra.json", &hex[..16])
}

pub fn identity(image: &Path) -> Value {
    let path = standardized(image).display().to_string();
    let mut v = json!({"path": path});
    if let Ok(md) = fs::metadata(image) {
        v["size"] = json!(md.len());
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            use windows_sys::Win32::Storage::FileSystem::{
                GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION,
            };
            if let Ok(file) = fs::File::open(image) {
                let mut info = BY_HANDLE_FILE_INFORMATION::default();
                // SAFETY: the file owns this handle throughout the call and info
                // is an initialized, correctly sized output buffer.
                if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } != 0 {
                    let id = (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow);
                    if id != 0 {
                        v["inode"] = json!(id.to_string());
                        v["volumeID"] = json!(info.dwVolumeSerialNumber);
                        v["created"] = json!(format!("{:08x}{:08x}", info.ftCreationTime.dwHighDateTime,
                            info.ftCreationTime.dwLowDateTime));
                    }
                }
            }
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            v["inode"] = json!(md.ino());
            v["volumeID"] = json!(md.dev());
        }
    }
    v
}

fn source_matches(a: &Value, b: &Value) -> bool {
    #[cfg(windows)]
    let keys = ["inode", "volumeID", "size", "created"];
    #[cfg(not(windows))]
    let keys = ["inode", "volumeID", "size"];
    keys.iter().all(|k| a.get(*k).is_some() && a.get(*k) == b.get(*k))
}

fn read_json(p: &Path) -> Option<Value> {
    // JSON scalars and arrays cannot carry an edit record. Never index,
    // migrate or remove these files as if they were a settings object.
    serde_json::from_slice::<Value>(&fs::read(p).ok()?).ok().filter(valid_edit)
}

fn valid_edit(v: &Value) -> bool {
    v.get("params").is_some_and(Value::is_object)
        && v.get("schemaVersion").map_or(true, |x| matches!(x.as_u64(), Some(1..=3)))
}

/// Write whole: a temporary beside the target, then a rename.
pub fn write_atomic(target: &Path, bytes: &[u8]) -> Result<(), String> {
    if let Some(dir) = target.parent() {
        fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    use std::io::Write;
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let (tmp, mut file) = loop {
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let path = target.with_file_name(format!(".fm-partial-{}-{id}", std::process::id()));
        match fs::File::create_new(&path) {
            Ok(file) => break (path, file),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e.to_string()),
        }
    };
    let result = file.write_all(bytes).and_then(|_|file.sync_all());
    drop(file);
    result.and_then(|_| fs::rename(&tmp, target)).map_err(|e| {
        let _ = fs::remove_file(tmp);
        e.to_string()
    })
}

fn replaced(record: &Value, image: &Path) -> bool {
    let Some(source) = record.get("source") else { return false };
    if source.get("inode").is_none() { return false; }
    let now = identity(image);
    now.get("inode").is_some() && !source_matches(source, &now)
}

pub struct SidecarStore {
    pub dir: PathBuf,
}

impl SidecarStore {
    pub fn checked(&self,image:&Path)->Result<Option<Value>,String>{
        self.lookup(image,false)
    }
    pub fn lookup(&self,image:&Path,migrate:bool)->Result<Option<Value>,String>{
        let p=self.path_for(image);
        if p.try_exists().map_err(|e|e.to_string())? && read_json(&p).is_none(){
            return Err(format!("Unreadable settings preserved: {}",p.display()));
        }
        let candidate=self.lookup_inner(image);
        // A failed migration must not silently fall through to an older record.
        if migrate {
            if let Some(edit)=candidate.as_ref() {
                if !p.try_exists().map_err(|e|e.to_string())? {self.save(image,edit)?;}
            }
        }
        Ok(candidate)
    }
    pub fn path_for(&self, image: &Path) -> PathBuf {
        let primary = existing_key(&self.dir,image);
        // A replacement must not overwrite or inherit the previous occupant's settings.
        if primary.is_file() && read_json(&primary).is_some_and(|v| replaced(&v, image)) {
            let id = identity(image);
            let digest = format!("{:x}", Sha256::digest(id.to_string().as_bytes()));
            return self.dir.join(format!("{}.{}.spektra.json", sidecar_key(image).trim_end_matches(".spektra.json"), &digest[..24]));
        }
        primary
    }

    /// The frame's sidecar, or `None` for a frame never edited. Recognises a
    /// moved file by its fingerprint and migrates a neighbour sidecar.
    #[cfg(test)]
    pub fn load(&self, image: &Path) -> Option<Value> {
        self.lookup(image,true).unwrap()
    }
    fn lookup_inner(&self, image: &Path) -> Option<Value> {
        let own = self.path_for(image);
        if let Some(v) = read_json(&own) {
            if !replaced(&v, image) {
                return Some(v);
            }
            // A new photograph occupies the old path. Never apply the old
            // settings to it or silently destroy the record of the original.
            return None;
        }
        if own.exists() { return None; }
        // Moved or renamed: a sidecar whose remembered file is gone and whose
        // fingerprint is this file's.
        let wanted = identity(image);
        if wanted.get("inode").is_some() {
            if let Ok(rd) = fs::read_dir(&self.dir) {
                for d in rd.filter_map(Result::ok) {
                    let p = d.path();
                    if !p.to_string_lossy().ends_with(".spektra.json") {
                        continue;
                    }
                    let Some(mut v) = read_json(&p) else { continue };
                    let Some(src) = v.get("source").cloned() else { continue };
                    let remembered = src.get("path").and_then(Value::as_str).unwrap_or("");
                    if !remembered.is_empty() && !Path::new(remembered).exists() && source_matches(&src, &wanted) {
                        v["source"] = wanted.clone();
                        return Some(v);
                    }
                }
            }
        }
        // A retained neighbour must never supersede a newer edit from the preview profile.
        if let Some(edit) = self.import_profile(image, &wanted, "app.framematter.windows.validation02") {
            return Some(edit);
        }
        // Copy external records. Editing a library never consumes its sidecars.
        let neighbours = [
            image.with_file_name(format!(
                "{}.spektra.json",
                image.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
            )),
            image.with_extension("spektra.json"),
        ];
        for (i,n) in neighbours.into_iter().enumerate() {
            if let Some(mut v) = read_json(&n) {
                let remembered = v.pointer("/source/path").and_then(Value::as_str);
                if v.pointer("/source/size").is_some() && v.pointer("/source/size") != wanted.get("size") { continue; }
                if let Some(path) = remembered {
                    if !path.replace('/', "\\").eq_ignore_ascii_case(&wanted.get("path")?.as_str()?.replace('/', "\\")) { continue; }
                    if replaced(&v, image) { continue; }
                    let name = path.rsplit(['/', '\\']).next().unwrap_or("");
                    if !name.eq_ignore_ascii_case(&image.file_name()?.to_string_lossy()) { continue; }
                } else if i == 1 {
                    let matches = expand(&[image.parent()?.to_string_lossy().into_owned()])
                        .into_iter().filter(|f| Path::new(&f.path).file_stem() == image.file_stem()).take(2).count();
                    if matches != 1 { continue; }
                }
                v["source"] = wanted.clone();
                return Some(v);
            }
        }
        self.import_profile(image, &wanted, "app.spektralab.desktop")
    }

    // 0.1 only stored the canonical path and size. Never search by content
    // or move the old record. A modified or recreated photo needs a new edit.
    fn import_profile(&self, image: &Path, wanted: &Value, from: &str) -> Option<Value> {
        let profile = self.dir.parent()?;
        if profile.file_name()? != "app.framematter.windows" {
            return None;
        }
        let old = existing_key(&profile.parent()?.join(from).join("Sidecars"),image);
        let mut v = read_json(&old)?;
        if replaced(&v, image) { return None; }
        let src = v.get("source")?;
        if !v.get("params")?.is_object() || src.get("path")?.as_str()? != wanted.get("path")?.as_str()?
            || src.get("size")?.as_u64()? != wanted.get("size")?.as_u64()? {
            return None;
        }
        let meta = fs::metadata(image).ok()?;
        let saved = fs::metadata(&old).ok()?.modified().ok()?;
        if meta.modified().ok()? > saved || meta.created().ok()? > saved {
            return None;
        }
        v["source"] = wanted.clone();
        Some(v)
    }

    pub fn save(&self, image: &Path, sidecar: &Value) -> Result<PathBuf, String> {
        if !image.is_file() && image.extension().and_then(|v| v.to_str()) != Some("spektrapair") { return Err(format!("Source unavailable: {}", image.display())); }
        if !valid_edit(sidecar) { return Err("Invalid settings object".into()); }
        let mut v = sidecar.clone();
        v["source"] = identity(image);
        let target = self.path_for(image);
        if target.try_exists().map_err(|e| e.to_string())? {
            let old = read_json(&target)
                .ok_or_else(|| format!("Unreadable settings preserved: {}", target.display()))?;
            if replaced(&old, image) {
                return Err(format!("Another photograph owns these settings: {}", target.display()));
            }
        }
        let bytes = serde_json::to_vec_pretty(&v).map_err(|e| e.to_string())?;
        write_atomic(&target, &bytes)?;
        Ok(target)
    }

    pub fn remove(&self, image: &Path) -> Result<(), String> {
        let p = self.path_for(image);
        if p.exists() {
            fs::remove_file(&p).map_err(|e| e.to_string())?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_01_sidecar_once_and_keeps_the_original() {
        let root = std::env::temp_dir().join(format!("fm-import-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let store = SidecarStore { dir: root.join("app.framematter.windows/Sidecars") };
        let image = root.join("a.tif");
        fs::write(&image, b"sample").unwrap();
        let old = root.join("app.spektralab.desktop/Sidecars").join(sidecar_key(&image));
        let mut v = json!({"source":{"path":identity(&image)["path"],"size":7},"params":{"x":1}});
        write_atomic(&old, v.to_string().as_bytes()).unwrap();
        assert!(store.load(&image).is_none());
        v["source"]["size"] = json!(6);
        write_atomic(&old, v.to_string().as_bytes()).unwrap();
        assert_eq!(store.load(&image).unwrap()["params"]["x"], 1);
        store.save(&image, &json!({"params":{"x":2}})).unwrap();
        assert_eq!(store.load(&image).unwrap()["params"]["x"], 2);
        assert_eq!(read_json(&old).unwrap(), v);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn interrupted_import_never_reports_success_or_overwrites_newer_edits() {
        let root=std::env::temp_dir().join(format!("fm-stage-{}",std::process::id()));
        fs::create_dir(&root).unwrap();
        let dir=root.join("app.framematter.windows/Sidecars");
        let store=SidecarStore{dir:dir.clone()};
        let image=root.join("a.tif");
        fs::write(&image,b"source").unwrap();
        let old=root.join("app.framematter.windows.validation02/Sidecars").join(sidecar_key(&image));
        let edit=json!({"source":identity(&image),"params":{"x":11}});
        write_atomic(&old,edit.to_string().as_bytes()).unwrap();
        write_atomic(&image.with_file_name("a.tif.spektra.json"),br#"{"params":{"x":0}}"#).unwrap();
        write_atomic(&dir,b"occupied").unwrap();
        assert!(store.lookup(&image,true).is_err());
        assert_eq!(fs::read(&dir).unwrap(),b"occupied");
        fs::rename(&dir,root.join("retained")).unwrap();
        assert_eq!(store.checked(&image).unwrap().unwrap()["params"]["x"],11);
        assert!(!dir.exists());
        assert_eq!(store.lookup(&image,true).unwrap().unwrap()["params"]["x"],11);
        store.save(&image,&json!({"params":{"x":12}})).unwrap();
        for _ in 0..2 {assert_eq!(store.lookup(&image,true).unwrap().unwrap()["params"]["x"],12);}
        assert_eq!(read_json(&old).unwrap(),edit);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn concurrent_writers_never_share_a_partial_file() {
        let root = std::env::temp_dir().join(format!("fm-concurrent-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let out = root.join("output");
        let barrier = std::sync::Barrier::new(4);
        std::thread::scope(|scope| {
            for i in 0..4 {
                let (file, start) = (&out, &barrier);
                scope.spawn(move || {
                    let bytes = vec![i; 262144];
                    start.wait();
                    for _ in 0..20 {
                        write_atomic(file, &bytes).unwrap();
                    }
                });
            }
        });
        let bytes = fs::read(&out).unwrap();
        assert_eq!(bytes.len(), 262144);
        assert!(bytes.iter().all(|b| *b == bytes[0]));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_neighbour_is_not_migrated_or_removed() {
        let root = std::env::temp_dir().join(format!("fm-invalid-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let image = root.join("test.tif");
        let neighbour = root.join("test.tif.spektra.json");
        let store = SidecarStore { dir: root.join("edits") };
        fs::write(&image, b"fixture").unwrap();
        for raw in ["{}", r#"{"params":[]}"#, r#"{"schemaVersion":4,"params":{}}"#, "[]", "null", "42", "false", r#""invalid""#] {
            fs::write(&neighbour, raw).unwrap();
            assert!(store.load(&image).is_none());
            assert_eq!(fs::read_to_string(&neighbour).unwrap(), raw);
            assert!(!store.path_for(&image).exists());
        }
        assert!(store.save(&image, &json!([])).is_err());
        fs::remove_file(neighbour).unwrap();
        fs::remove_file(image).unwrap();
        fs::remove_dir(root).unwrap();
    }

    #[test]
    fn key_is_name_and_sixteen_hex() {
        let root = if cfg!(windows) { "C:/photos" } else { "/photos" };
        let k = sidecar_key(&Path::new(root).join("a/../b/DSC_0001.NEF"));
        assert!(k.starts_with("DSC_0001.NEF-"));
        assert!(k.ends_with(".spektra.json"));
        let hex = &k["DSC_0001.NEF-".len()..k.len() - ".spektra.json".len()];
        assert_eq!(hex.len(), 16);
        // `..` resolved: the same key as the standardized path.
        assert_eq!(k, sidecar_key(&Path::new(root).join("b/DSC_0001.NEF")));
        // sha256("/photos/b/DSC_0001.NEF")[:16], computed independently.
        let expected = if cfg!(windows) { r"C:\photos\b\DSC_0001.NEF" } else { "/photos/b/DSC_0001.NEF" };
        let d = Sha256::digest(expected.as_bytes());
        let want: String = d.iter().take(8).map(|b| format!("{b:02x}")).collect();
        assert_eq!(hex, want);
    }

    #[test]
    fn read_only_legacy_lookup_never_copies_a_sidecar() {
        let root=std::env::temp_dir().join(format!("fm-readonly-{}",std::process::id()));
        fs::create_dir(&root).unwrap();
        let image=root.join("source.tif");
        fs::write(&image,b"sample").unwrap();
        let legacy=root.join("source.tif.spektra.json");
        let data=br#"{"params":{"simulateCapture":true}}"#;
        fs::write(&legacy,data).unwrap();
        let store=SidecarStore{dir:root.join("Sidecars")};
        let edit=store.checked(&image).unwrap().unwrap();
        let copied=store.dir.exists();
        assert_eq!(fs::read(&legacy).unwrap(),data);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(edit["params"]["simulateCapture"],true);
        assert!(!copied);
    }
    #[test]
    fn save_load_and_neighbour_migration() {
        let root = std::env::temp_dir().join(format!("spk-sidecar-test-{}", std::process::id()));
        let photos = root.join("photos");
        fs::create_dir_all(&photos).unwrap();
        let img = photos.join("x.tif");
        fs::write(&img, b"not really a tiff").unwrap();
        let store = SidecarStore { dir: root.join("Sidecars") };
        assert!(store.load(&img).is_none());
        // A neighbour sidecar is migrated into the store.
        fs::write(photos.join("x.tif.spektra.json"), br#"{"schemaVersion":3,"params":{}}"#).unwrap();
        let v = store.load(&img).unwrap();
        assert_eq!(v["schemaVersion"], 3);
        assert!(photos.join("x.tif.spektra.json").exists());
        assert!(store.path_for(&img).exists());
        // Moved: same inode, old path gone.
        let moved = photos.join("y.tif");
        fs::rename(&img, &moved).unwrap();
        #[cfg(any(unix, windows))]
        {
            let v = store.load(&moved).unwrap();
            assert_eq!(v["schemaVersion"], 3);
            assert!(store.path_for(&moved).exists());
        }
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn image_filter() {
        assert!(is_image(Path::new("a/B.NEF")));
        assert!(is_image(Path::new("a/b.tiff")));
        assert!(!is_image(Path::new("a/b.xmp")));
        assert!(!is_image(Path::new("a/b.spektra.json")));
    }
}
