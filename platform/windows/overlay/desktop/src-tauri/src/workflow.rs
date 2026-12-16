use crate::files;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
    process::Command,
};
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

fn app_folder(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}
fn fingerprint(path: &Path) -> Result<String, String> {
    let mut f = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hash = Sha256::new();
    std::io::copy(&mut f, &mut hash).map_err(|e| e.to_string())?;
    Ok(format!("{:x}", hash.finalize()))
}
#[tauri::command]
pub async fn choose_application(app: AppHandle) -> Result<Option<String>, String> {
    let Some(file) = app
        .dialog()
        .file()
        .add_filter("Application", &["exe"])
        .blocking_pick_file()
    else {
        return Ok(None);
    };
    let path = file.into_path().map_err(|e| e.to_string())?;
    if !path.is_absolute()
        || !path.is_file()
        || !path
            .extension()
            .is_some_and(|s| s.eq_ignore_ascii_case("exe"))
    {
        return Err("Select an installed .exe".into());
    }
    let sha = fingerprint(&path)?;
    let name = path.file_name().unwrap().to_string_lossy();
    let id = format!("{}-{}", &sha[..20], name);
    let data = json!({"path":path,"sha":sha});
    files::write_atomic(
        &app_folder(&app)?.join("ApprovedApplications").join(format!("{id}.json")),
        data.to_string().as_bytes(),
    )?;
    Ok(Some(id))
}
pub fn launch(app: &AppHandle, id: &str, path: &Path) -> Result<(), String> {
    if !id.to_ascii_lowercase().ends_with(".exe")
        || id.contains(['/', ':', '\\'])
    {
        return Err("Select an application again".into());
    }
    let raw = fs::read(app_folder(app)?.join("ApprovedApplications").join(format!("{id}.json")))
        .map_err(|e| e.to_string())?;
    let app: Value = serde_json::from_slice(&raw).map_err(|e| e.to_string())?;
    let exe = PathBuf::from(app["path"].as_str().ok_or("Missing application")?);
    if !exe.is_absolute() || fingerprint(&exe)? != app["sha"].as_str().unwrap_or("") {
        return Err("Application changed. Select it again.".into());
    }
    Command::new(exe)
        .arg(path)
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}
#[tauri::command]
pub async fn pair_read(path: String) -> Result<Value, String> {
    let p = PathBuf::from(path);
    if !p
        .extension()
        .is_some_and(|s| s.eq_ignore_ascii_case("spektrapair"))
    {
        return Err("Expected .spektrapair".into());
    }
    let mut bytes = Vec::new();
    fs::File::open(&p)
        .map_err(|e| e.to_string())?
        .take(4194305)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() > 4194304 {
        return Err("Pair too large".into());
    }
    serde_json::from_slice(&bytes).map_err(|e| e.to_string())
}
#[tauri::command]
pub async fn workflow_save(
    app: AppHandle,
    kind: String,
    data: Value,
) -> Result<Option<String>, String> {
    let (label, ext) = match kind.as_str() {
        "pair" => ("Half-Frame", "spektrapair"),
        "report" => ("FrameMatter-diagnostics", "json"),
        _ => return Err("Invalid format".into()),
    };
    let Some(file) = app
        .dialog()
        .file()
        .add_filter(label, &[ext])
        .set_file_name(format!("{label}.{ext}"))
        .blocking_save_file()
    else {
        return Ok(None);
    };
    let path = file.into_path().map_err(|e| e.to_string())?;
    if !path
        .extension()
        .is_some_and(|s| s.eq_ignore_ascii_case(ext))
    {
        return Err(format!("Expected .{ext}"));
    }
    let raw = serde_json::to_vec_pretty(&data).map_err(|e| e.to_string())?;
    files::write_atomic(&path, &raw)?;
    Ok(Some(path.to_string_lossy().into_owned()))
}

use std::io::Write;
use std::time::{SystemTime, UNIX_EPOCH};
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
pub struct Trace {
    root: PathBuf,
    config: PathBuf,
    prefs: Value,
    name: String,
    previous: Option<bool>,
    events: u64,
}
impl Trace {
    pub fn new(base: PathBuf) -> Self {
        let config = base.join("diagnostics.json");
        let prefs = fs::read(&config)
            .ok()
            .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
            .unwrap_or_else(|| json!({}));
        let root = prefs["directory"]
            .as_str()
            .map(PathBuf::from)
            .unwrap_or_else(|| base.join("Diagnostics"));
        let name = format!("fm-session-{}-{}.jsonl", now(), std::process::id());
        let mut t = Self {
            root,
            config,
            prefs,
            name,
            previous: None,
            events: 0,
        };
        if let Some((_, _, last)) = t.logs().last() {
            t.previous = fs::read_to_string(last)
                .ok()
                .map(|s| s.lines().last().unwrap_or("").contains("\"shutdown\""));
        }
        t.event("start", 0, true, None);
        t.prune(false);
        t
    }
    fn logs(&self) -> Vec<(u64, u64, PathBuf)> {
        let mut files = Vec::new();
        if let Ok(dir) = fs::read_dir(&self.root) {
            for e in dir.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                let Some(tag) = name
                    .strip_prefix("fm-session-")
                    .and_then(|s| s.strip_suffix(".jsonl"))
                else {
                    continue;
                };
                let Some((ts, pid)) = tag.split_once('-') else {
                    continue;
                };
                if pid.parse::<u32>().is_err() {
                    continue;
                }
                if let (Ok(t), Ok(m)) = (ts.parse::<u64>(), e.metadata()) {
                    if m.is_file() && !e.path().is_symlink() {
                        files.push((t, m.len(), e.path()))
                    }
                }
            }
        }
        files.sort();
        files
    }
    fn prune(&self, clear: bool) {
        let max = self.prefs["files"].as_u64().unwrap_or(30).clamp(1, 500);
        let days = self.prefs["days"].as_u64().unwrap_or(14).clamp(1, 365);
        let limit = self.prefs["mb"].as_u64().unwrap_or(100).clamp(10, 10000) * 1000000;
        let mut bytes = 0;
        for (i, (stamp, len, p)) in self.logs().into_iter().rev().enumerate() {
            bytes += len;
            if p != self.root.join(&self.name)
                && (clear
                    || bytes > limit
                    || i as u64 >= max
                    || now().saturating_sub(stamp) > days * 86400)
            {
                let _ = fs::remove_file(p);
            }
        }
    }
    fn event(&mut self, op: &str, ms: u64, ok: bool, details: Option<Value>) {
        self.events += 1;
        if fs::create_dir_all(&self.root).is_err() {
            return;
        }
        if let Ok(mut f) = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.root.join(&self.name))
        {
            let _ = writeln!(
                f,
                "{}",
                json!({"time":now(),"method":op,"ok":ok,"ms":ms,"metrics":details})
            );
        }
    }
    pub fn record(&mut self, op: &str, ms: u64, reply: &crate::host::Reply) {
        let h = reply.as_ref().ok().map(|r| &r.0);
        let ok = h.is_some_and(|v| v["ok"] == true);
        let level = self.prefs["level"].as_str().unwrap_or("info");
        if ok
            && (level == "error"
                || (level != "debug"
                    && !matches!(
                        op,
                        "open" | "redecode" | "render" | "write_image" | "export_di"
                    )))
        {
            return;
        }
        self.event(op,ms,ok,h.map(|v|json!({"timings":v["result"]["timings_ms"],"cache":v["result"]["cache_hit"],"error":v["error"]["code"]})));
    }
    pub fn end(&mut self) {
        self.event("shutdown", 0, true, None);
        self.prune(false)
    }
}
#[tauri::command]
pub async fn trace_settings(
    app: AppHandle,
    state: tauri::State<'_, crate::AppState>,
    action: String,
    options: Value,
) -> Result<Value, String> {
    let dir = if action == "choose" {
        app.dialog()
            .file()
            .blocking_pick_folder()
            .and_then(|p| p.into_path().ok())
    } else {
        None
    };
    let mut t = state.trace.lock().map_err(|e| e.to_string())?;
    if let Some(dir) = dir {
        t.end();
        t.root = dir.join("FrameMatter-Diagnostics");
        t.prefs["directory"] = json!(t.root);
        t.event("start", 0, true, None);
    }
    if action == "save" || action == "choose" {
        for k in ["days", "files", "mb", "level"] {
            if !options[k].is_null() {
                t.prefs[k] = options[k].clone()
            }
        }
        files::write_atomic(&t.config, t.prefs.to_string().as_bytes())?;
        t.prune(false)
    }
    if action == "clear" {
        t.prune(true);
        fs::write(t.root.join(&t.name), b"").map_err(|e| e.to_string())?;
        t.event("cleared", 0, true, None)
    }
    let mut rows = Vec::new();
    if action == "bundle" {
        for (_, _, path) in t.logs().iter().rev().take(5) {
            if let Ok(f) = fs::File::open(path) {
                rows.extend(
                    std::io::BufRead::lines(std::io::BufReader::new(f))
                        .take(5000)
                        .filter_map(|s| serde_json::from_str::<Value>(&s.ok()?).ok()),
                );
            }
        }
    }
    Ok(
        json!({"prefs":t.prefs,"file":t.name,"directory":t.root,"previous":t.previous,"events":t.events,"logs":rows}),
    )
}
