// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//! FrameMatter's Tauri core: the window, the engine host process, and the
//! narrow file commands the webview needs. Everything else — the interface,
//! the session, the menus — is the TypeScript app in `desktop/src`.

mod workflow;
#[cfg(windows)]
mod recycle;
pub mod files;
pub mod framing;
pub mod host;
#[cfg(windows)]
mod shared_frame;

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{json, Value};
use tauri::ipc::{InvokeBody, Request, Response};
use tauri::{AppHandle, Emitter, Manager, State};

use host::HostManager;

struct AppState {
    watched: Mutex<Option<(PathBuf,PathBuf)>>,
    trace: Mutex<workflow::Trace>,
    host: Arc<HostManager>,
    sidecars: files::SidecarStore,
    /// Paths from the command line (open-with) not yet taken by the webview.
    launch_paths: Mutex<Vec<String>>,
}

fn reply_bytes(reply: host::Reply) -> Response {
    match reply {
        Ok((_, packet)) => Response::new(packet),
        Err(e) => Response::new(framing::encode(&e.to_header(), &[])),
    }
}

fn timeout_of(ms: Option<u64>) -> Duration {
    Duration::from_millis(ms.unwrap_or(120_000).clamp(1_000, 3_600_000))
}

/// One host request. The reply is the protocol's framing (header + pixels) as
/// one binary response; `src/host/client.ts` splits it.
#[tauri::command]
async fn host_request(
    webview: tauri::Webview,
    share_ticket: Option<String>,
    state: State<'_, AppState>,
    method: String,
    params: Value,
    timeout_ms: Option<u64>,
) -> Result<Response, String> {
    let started=std::time::Instant::now();
    let mut reply = state.host.request(&method, params, &[], timeout_of(timeout_ms)).await;
    if let Ok(mut trace)=state.trace.lock(){trace.record(&method,started.elapsed().as_millis() as u64,&reply)}
    #[cfg(windows)]
    if method == "render" {
        if let (Some(ticket),Ok((_,packet)))=(share_ticket,reply.as_mut()){
            let bytes = std::mem::take(packet);
            return Ok(Response::new(shared_frame::deliver(webview,ticket,bytes).await));
        }
    }
    #[cfg(not(windows))]
    let _=(webview,share_ticket);
    Ok(reply_bytes(reply))
}

#[tauri::command]
fn frame_received(ticket: String) {
    #[cfg(windows)]
    shared_frame::acknowledge(&ticket);
    #[cfg(not(windows))]
    let _=ticket;
}

/// A request that carries a binary payload (an image to write). The body is a
/// frame: `{method, params, timeout_ms?}` + payload.
#[tauri::command]
async fn host_request_upload(state: State<'_, AppState>, request: Request<'_>) -> Result<Response, String> {
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err("host_request_upload takes a raw body".into());
    };
    let (header, payload) = framing::decode_one(bytes)?;
    let method = header["method"].as_str().ok_or("missing method")?.to_string();
    let params = header.get("params").cloned().unwrap_or(json!({}));
    let timeout = timeout_of(header.get("timeout_ms").and_then(Value::as_u64));
    let started=std::time::Instant::now();
    let reply = state.host.request(&method, params, payload, timeout).await;
    if let Ok(mut trace)=state.trace.lock(){trace.record(&method,started.elapsed().as_millis() as u64,&reply)}
    Ok(reply_bytes(reply))
}

#[tauri::command]
fn host_state(state: State<'_, AppState>) -> Value {
    state.host.state()
}

#[tauri::command]
fn host_diagnostics(state: State<'_, AppState>) -> Value {
    state.host.diagnostics()
}

#[tauri::command]
async fn host_restart(state: State<'_, AppState>) -> Result<(), String> {
    let host = Arc::clone(&state.host);
    tauri::async_runtime::spawn(async move { host.restart().await });
    Ok(())
}

#[tauri::command]
async fn list_images(dir: String,recursive:Option<bool>) -> Result<Vec<files::Entry>, String> {
    tauri::async_runtime::spawn_blocking(move||files::list_tree(&PathBuf::from(dir),recursive.unwrap_or(false))).await.map_err(|e|e.to_string())?
}

#[tauri::command]
fn expand_paths(paths: Vec<String>) -> Vec<files::Entry> {
    files::expand(&paths)
}

// The isolated WebView profile is on the application's local data volume.
// Return available-to-caller bytes, respecting per-user disk quotas.
#[tauri::command]
fn preset_disk_free(app: AppHandle) -> Option<u64> {
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;
        use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
        let mut dir = app.path().app_local_data_dir().ok()?;
        while !dir.is_dir() {
            if !dir.pop() {return None;}
        }
        let wide: Vec<u16> = dir.as_os_str().encode_wide().chain(Some(0)).collect();
        let mut free = 0u64;
        let ok = unsafe {
            GetDiskFreeSpaceExW(wide.as_ptr(), &mut free, std::ptr::null_mut(), std::ptr::null_mut())
        };
        (ok != 0).then_some(free)
    }
    #[cfg(not(windows))]
    { let _ = app; None }
}

#[tauri::command]
fn allow_card_hint(image: String) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;
        use std::os::windows::fs::MetadataExt;
        use std::path::{Path,Component,Prefix};
        use windows_sys::Win32::Storage::FileSystem::{
            GetDriveTypeW,FILE_ATTRIBUTE_REPARSE_POINT,FILE_ATTRIBUTE_OFFLINE
        };
        let path = Path::new(&image);
        if !path.is_absolute(){return false;}
        let Some(Component::Prefix(prefix))=path.components().next() else {return false;};
        if !matches!(prefix.kind(),Prefix::Disk(_)){return false;}
        let Some(root)=path.ancestors().last() else {return false;};
        let wide:Vec<u16>=root.as_os_str().encode_wide().chain(Some(0)).collect();
        // DRIVE_FIXED. Check each component before following a directory junction.
        if unsafe {GetDriveTypeW(wide.as_ptr())}!=3{return false;}
        let mut prefix=PathBuf::new();
        for part in path.components(){
            prefix.push(part);
            if matches!(part,Component::Prefix(_)|Component::RootDir){continue}
            if !matches!(part,Component::Normal(_)){return false}
            let Ok(meta)=std::fs::symlink_metadata(&prefix) else {return false;};
            if meta.file_attributes() & (FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)!=0{return false;}
        }
        path.is_file()
    }
    #[cfg(not(windows))]
    {let _ = image; false}
}

#[tauri::command]
fn card_sidecar(state: State<'_, AppState>, image: String) -> Result<Option<Value>,String> {
    state.sidecars.lookup(&PathBuf::from(image), false)
}

#[tauri::command]
fn preview_identity(image:String)->Result<Value,String>{
    files::projects::fingerprint(&image)
}

#[tauri::command]
async fn project(state:State<'_,AppState>, mode:State<'_,AgentMode>, op:String, id:String, data:Value)->Result<Value,String>{
    let dir=state.sidecars.dir.with_file_name("Projects");
    if op=="recycle" && mode.active {return Err("Interactive project window required".into())}
    tauri::async_runtime::spawn_blocking(move||{
    static LOCK:Mutex<()>=Mutex::new(());
    let _guard=LOCK.lock().map_err(|_|"Project lock unavailable")?;
    let db=files::projects::Projects(dir);
    #[cfg(windows)]
    if op=="recycle" {
        let record=db.removed_record(&id)?;
        recycle::send(record)?;
        return Ok(Value::Bool(true));
    }
    db.run(&op,&id,data)
    }).await.map_err(|e|e.to_string())?
}

#[tauri::command]
fn sidecar_load(state: State<'_, AppState>, mode:State<'_,AgentMode>, image: String) -> Result<Option<Value>,String> {
    // Only an interactive legacy editor may migrate on open. Agents and
    // project imports read old edits without touching the shared store.
    state.sidecars.lookup(&PathBuf::from(image),!mode.active)
}

#[tauri::command]
fn sidecar_save(state: State<'_, AppState>, image: String, sidecar: Value) -> Result<String, String> {
    state.sidecars.save(&PathBuf::from(image), &sidecar).map(|p| p.display().to_string())
}

#[tauri::command]
fn sidecar_stamp(state: State<'_, AppState>, image: String) -> String {
    let path=PathBuf::from(image);
    let mut watch=state.watched.lock().unwrap_or_else(|e|e.into_inner());
    if watch.as_ref().map(|(p,_)|p)!=Some(&path) {
        let file=state.sidecars.path_for(&path);
        *watch=Some((path,file));
    }
    let file=&watch.as_ref().unwrap().1;
    std::fs::metadata(file).map(|m|format!("{:?}:{}",m.modified(),m.len())).unwrap_or_default()
}

#[tauri::command]
fn sidecar_path(state: State<'_, AppState>, image: String) -> String {
    state.sidecars.path_for(&PathBuf::from(image)).display().to_string()
}

#[tauri::command]
fn sidecar_remove(state: State<'_, AppState>, image: String) -> Result<(), String> {
    state.sidecars.remove(&PathBuf::from(image))
}

/// Small JSON documents the app keeps beside its sidecars (export recipes, a
/// folder's order). `name` is a bare file name inside `<app data>/<area>/`.
#[tauri::command]
fn store_read(app: AppHandle, area: String, name: String) -> Result<Option<Value>, String> {
    let p = store_path(&app, &area, &name)?;
    if !p.exists() && matches!((area.as_str(),name.as_str()), ("Export","recipes.json") | ("Pairs","index.json")) {
        let profile = app.path().app_data_dir().map_err(|e| e.to_string())?;
        if profile.file_name().and_then(|x| x.to_str()) == Some("app.framematter.windows") {
            if let Some(root) = profile.parent() {
                for id in ["app.framematter.windows.validation02", "app.spektralab.desktop"] {
                    let old=root.join(id).join(&area).join(&name);
                    if let Ok(bytes)=std::fs::read(old) {
                        if let Ok(Value::Array(rows))=serde_json::from_slice(&bytes) {
                            return Ok(Some(Value::Array(rows)));
                        }
                    }
                }
            }
        }
    }
    if !p.try_exists().map_err(|e|e.to_string())? {return Ok(None)}
    let raw=std::fs::read(&p).map_err(|e|e.to_string())?;
    let data:Value=serde_json::from_slice(&raw).map_err(|e|format!("Unreadable {name}: {e}"))?;
    if matches!((area.as_str(),name.as_str()),("Export","recipes.json")|("Pairs","index.json")) && !data.is_array(){
        return Err(format!("Invalid {name}"))
    }
    Ok(Some(data))
}

#[tauri::command]
fn store_write(app: AppHandle, area: String, name: String, value: Value) -> Result<(), String> {
    let p = store_path(&app, &area, &name)?;
    if matches!((area.as_str(),name.as_str()),("Export","recipes.json")|("Pairs","index.json")){
        if !value.is_array(){return Err(format!("Invalid {name}"))}
        store_read(app,area,name)?;
    }
    files::write_atomic(&p, &serde_json::to_vec_pretty(&value).map_err(|e| e.to_string())?)
}

fn store_path(app: &AppHandle, area: &str, name: &str) -> Result<PathBuf, String> {
    let ok = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c)) && !s.starts_with('.');
    if area.trim_end_matches('.').eq_ignore_ascii_case("Projects") || area.trim_end_matches('.').eq_ignore_ascii_case("ApprovedApplications") || !ok(area) || !ok(name) {
        return Err("bad store name".into());
    }
    Ok(app.path().app_data_dir().map_err(|e| e.to_string())?.join(area).join(name))
}

#[tauri::command]
fn open_export(path:String)->Result<(),String>{
    let p=PathBuf::from(path);
    if !p.is_absolute()||!p.is_file()||!matches!(p.extension().and_then(|s|s.to_str()),Some("jpg"|"tif"|"png")){
        return Err("Expected an exported image".into())
    }
    tauri_plugin_opener::open_path(p,None::<&str>).map_err(|e|e.to_string())
}

#[tauri::command]
fn path_exists(path: String) -> bool {
    PathBuf::from(path).exists()
}

/// Make an export folder (and its parents). Only absolute paths.
#[tauri::command]
fn ensure_dir(path: String) -> Result<(), String> {
    let p = PathBuf::from(&path);
    if !p.is_absolute() {
        return Err(format!("{path} is not absolute"));
    }
    std::fs::create_dir_all(&p).map_err(|e| format!("{path}: {e}"))
}

#[tauri::command]
fn take_launch_paths(state: State<'_, AppState>) -> Vec<String> {
    std::mem::take(&mut *state.launch_paths.lock().unwrap())
}

// WebView2 normally owns the entire client area. While the pointer is over
// maximize, expose that button to the native hit tester so Windows 11 can
// show Snap Layouts. The web button remains the keyboard/fallback control.
#[cfg(windows)]
mod caption {
    use std::ptr::{null, null_mut};
    use windows_sys::{
        core::w,
        Win32::{
            Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
            Graphics::Gdi::*,
            UI::{
                HiDpi::GetDpiForWindow,
                Input::KeyboardAndMouse::{SetCapture, ReleaseCapture, GetCapture},
                Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass},
                WindowsAndMessaging::*,
            },
        },
    };

    const ID: usize = 0x464D;
    const ACTIVE: *const u16 = w!("FrameMatter.MaximizeHover");

    unsafe fn button(hwnd: HWND) -> RECT {
        let mut r = RECT::default();
        GetClientRect(hwnd, &mut r);
        let dpi = GetDpiForWindow(hwnd) as i32;
        // Paint the full 45 × 43 CSS button. HTTOP still wins over HTCLIENT.
        r.left = r.right - 90 * dpi / 96;
        r.right -= 45 * dpi / 96;
        r.top = 0;
        r.bottom = 43 * dpi / 96;
        r
    }

    unsafe fn reset(hwnd: HWND) {
        let view = RemovePropW(hwnd, ACTIVE);
        if !view.is_null() && GetParent(view) == hwnd {
            KillTimer(hwnd, ID);
            SetWindowRgn(view, null_mut(), 1);
        }
    }

    unsafe fn paint(hwnd: HWND) {
        let dc = GetDC(hwnd);
        if dc.is_null() { return; }
        let r = button(hwnd);
        let bg = CreateSolidBrush(0x444545);
        let fg = CreateSolidBrush(0xf3f7f9);
        FillRect(dc, &r, bg);
        // Match the SVG outer bounds and its one CSS pixel stroke at this DPI.
        let dpi = GetDpiForWindow(hwnd) as i32;
        let px = |n: i32| (n * dpi + 48) / 96;
        let x = (r.left + r.right - px(10)) / 2;
        let y = (r.bottom - px(10)) / 2;
        let frame = |left, top, right, bottom| {
            let mut rect = RECT { left, top, right, bottom };
            FillRect(dc, &rect, fg);
            InflateRect(&mut rect, -px(1), -px(1));
            FillRect(dc, &rect, bg);
        };
        if IsZoomed(hwnd) != 0 {
            frame(x+px(2), y, x+px(10), y+px(8));
            frame(x, y+px(2), x+px(8), y+px(10));
        } else {
            frame(x, y, x+px(10), y+px(10));
        }
        DeleteObject(fg);
        DeleteObject(bg);
        ReleaseDC(hwnd,dc);
    }

    unsafe extern "system" fn hit(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM, id: usize, _: usize) -> LRESULT {
        if msg == WM_NCDESTROY { RemoveWindowSubclass(hwnd, Some(hit), id); }
        // A frameless window has no default caption button click handler.
        // Capture until release so dragging away cancels the click.
        if !GetPropW(hwnd, ACTIVE).is_null() {
            if msg == WM_NCLBUTTONDOWN && w == HTMAXBUTTON as usize {
                SetCapture(hwnd);
                return 0;
            }
            if GetCapture() == hwnd {
                if msg == WM_LBUTTONUP {
                    ReleaseCapture();
                    let p = POINT {x:l as i16 as i32, y:(l>>16) as i16 as i32};
                    if PtInRect(&button(hwnd), p) != 0 {
                        let cmd = if IsZoomed(hwnd) != 0 { SC_RESTORE } else { SC_MAXIMIZE };
                        PostMessageW(hwnd, WM_SYSCOMMAND, cmd as usize, 0);
                    }
                    return 0;
                }
                if msg == WM_TIMER && w == ID { return 0; }
            }
        }
        if msg == WM_TIMER && w == ID {
            let mut p = POINT::default();
            if GetCursorPos(&mut p) == 0 || ScreenToClient(hwnd, &mut p) == 0 ||
                PtInRect(&button(hwnd), p) == 0 {
                reset(hwnd);
            }
            return 0;
        }
        if matches!(msg, WM_SIZE | WM_ACTIVATE | WM_DPICHANGED | WM_NCDESTROY) {
            reset(hwnd);
        }
        let result = DefSubclassProc(hwnd, msg, w, l);
        if !GetPropW(hwnd, ACTIVE).is_null() {
            if msg == WM_NCHITTEST && result == HTCLIENT as isize {
                let mut p = POINT {x:l as i16 as i32, y:(l>>16) as i16 as i32};
                if ScreenToClient(hwnd, &mut p) != 0 && PtInRect(&button(hwnd), p) != 0 {
                    return HTMAXBUTTON as isize;
                }
            } else if msg == WM_PAINT {
                paint(hwnd);
            }
        }
        result
    }

    pub fn hover(hwnd: HWND) {
        unsafe {
            if !GetPropW(hwnd, ACTIVE).is_null() { return; }
            let view = FindWindowExW(hwnd, null_mut(), w!("WRY_WEBVIEW"), null());
            let mut p = POINT::default();
            let r = button(hwnd);
            if view.is_null() || GetCursorPos(&mut p) == 0 || ScreenToClient(hwnd, &mut p) == 0 ||
                PtInRect(&r,p) == 0 || SetWindowSubclass(hwnd, Some(hit), ID, 0) == 0 { return; }
            let mut bounds = RECT::default();
            if GetClientRect(view, &mut bounds) == 0 { return; }
            let region = CreateRectRgnIndirect(&bounds);
            let cut = CreateRectRgnIndirect(&r);
            let ok = CombineRgn(region,region,cut,RGN_DIFF) != 0;
            DeleteObject(cut);
            if !ok || SetPropW(hwnd, ACTIVE, view) == 0 || SetWindowRgn(view,region,1) == 0 {
                RemovePropW(hwnd, ACTIVE);
                DeleteObject(region);
                return;
            }
            // WM_NCMOUSELEAVE can arrive during the WebView handoff itself.
            // Check the actual pointer only while the native button is exposed.
            if SetTimer(hwnd, ID, 40, None) == 0 { reset(hwnd); return; }
            paint(hwnd);
        }
    }
}

#[tauri::command]
fn maximize_hover(window: tauri::WebviewWindow) {
    #[cfg(windows)]
    if let Ok(hwnd) = window.hwnd() { caption::hover(hwnd.0); }
}

// An owned modal dialog also covers Alt+F4 and taskbar close requests.
// Cancel is the default, so a stray Enter never confirms exit.
#[tauri::command]
fn confirm_close(window: tauri::WebviewWindow, chinese: bool) -> bool {
    #[cfg(windows)]
    {
        #[link(name = "user32")]
        unsafe extern "system" {
            fn MessageBoxW(owner: isize, text: *const u16, caption: *const u16, flags: u32) -> i32;
        }
        let Ok(owner) = window.hwnd() else { return false };
        let wide = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<_>>();
        let text = wide(if chinese { "确定要关闭 FrameMatter 吗？" } else { "Close FrameMatter?" });
        let title = wide("FrameMatter");
        // MB_OKCANCEL | MB_ICONQUESTION | MB_DEFBUTTON2, IDOK
        unsafe { MessageBoxW(owner.0 as isize, text.as_ptr(), title.as_ptr(), 0x121) == 1 }
    }
    #[cfg(not(windows))]
    { let _ = (window, chinese); false }
}

#[tauri::command]
fn app_paths(app: AppHandle, state: State<'_, AppState>) -> Value {
    let p = app.path();
    json!({
        "appData": p.app_data_dir().map(|d| d.display().to_string()).unwrap_or_default(),
        "sidecars": state.sidecars.dir.display().to_string(),
        "logs": p.app_log_dir().map(|d| d.display().to_string()).unwrap_or_default(),
        "home": p.home_dir().map(|d| d.display().to_string()).unwrap_or_default(),
        "pictures": p.picture_dir().map(|d| d.display().to_string()).unwrap_or_default(),
        "os": std::env::consts::OS,
        "version": app.package_info().version.to_string(),
    })
}

fn file_args(argv: &[String]) -> Vec<String> {
    argv.iter()
        .skip(1)
        .filter(|a| !a.starts_with('-'))
        .filter(|a| PathBuf::from(a).exists())
        .cloned()
        .collect()
}

// Only the two FrameMatter-owned web storage records are read. Do not parse
// Chromium's database, copy the browser profile or rewrite the old records.
#[derive(Default)]
struct ProfileImport(Mutex<Option<std::sync::mpsc::SyncSender<Value>>>);

#[tauri::command]
fn return_profile(window: tauri::WebviewWindow, state: State<'_, ProfileImport>, settings: Option<String>, looks: Option<String>) -> Result<(),String> {
    if window.label()!="previous-profile" {return Err("Not a migration window".into())}
    let guard=state.0.lock().map_err(|_|"Profile import busy")?;
    if let Some(tx)=guard.as_ref(){
        tx.try_send(json!({"settings":settings,"looks":looks})).map_err(|_|"Profile import ended")?;
    }
    Ok(())
}

#[tauri::command]
async fn previous_profile(window: tauri::WebviewWindow, app: AppHandle) -> Result<Option<Value>,String> {
    if window.label()!="main" {return Err("Only the editor can import preferences".into())}
    let id=app.config().identifier.as_str();
    if id!="app.framematter.windows" {return Ok(None)}
    let current=app.path().app_local_data_dir().map_err(|e|e.to_string())?;
    let old=current.parent().ok_or("No application storage")?.join("app.spektralab.desktop");
    if !old.join("EBWebView/Default/Local Storage/leveldb/CURRENT").is_file(){return Ok(None)}
    let (tx,rx)=std::sync::mpsc::sync_channel(1);
    {
        let state=app.state::<ProfileImport>();
        let mut guard=state.0.lock().map_err(|_|"Profile busy")?;
        if guard.is_some(){return Err("Profile import in progress".into())}
        *guard=Some(tx);
    }
    let reader=tauri::WebviewWindowBuilder::new(&app,"previous-profile",tauri::WebviewUrl::App("index.html?previous-profile".into()))
        .visible(false).focused(false).skip_taskbar(true).data_directory(old).build();
    let result=match reader {
        Ok(w)=>{
            let result=tauri::async_runtime::spawn_blocking(move||rx.recv_timeout(Duration::from_secs(12))).await;
            let _=w.destroy();
            match result {Ok(Ok(v))=>Ok(Some(v)),_=>Err("Could not read old preferences".to_owned())}
        }
        Err(e)=>Err(e.to_string())
    };
    *app.state::<ProfileImport>().0.lock().map_err(|_|"Profile busy")?=None;
    result
}

// Local stdio only. Never open a listener or grant access through a CLI flag.
#[derive(Default)]
struct AgentMode { active: bool, mcp: bool, args: Mutex<Option<Vec<String>>> }
fn access_file(app:&AppHandle)->Result<PathBuf,String>{
    Ok(app.path().app_data_dir().map_err(|e|e.to_string())?.join("AgentAccess.json"))
}
fn agent_enabled(app:&AppHandle)->bool{
    access_file(app).ok().and_then(|p|std::fs::read(p).ok()).is_some_and(|s|s==b"true")
}
#[tauri::command]
fn agent_settings(window:tauri::WebviewWindow,app:AppHandle,mode:State<'_,AgentMode>,enabled:Option<bool>,edit:Option<bool>,export:Option<bool>)->Result<Value,String>{
    let rights=access_file(&app)?.with_file_name("AgentRights.json");
    let mut flags=match std::fs::read(&rights) {
      Ok(s)=>serde_json::from_slice::<Value>(&s).ok().filter(Value::is_object).unwrap_or(json!({})),
      Err(e) if e.kind()==std::io::ErrorKind::NotFound=>json!({"edit":true,"export":true}),
      Err(_)=>json!({})
    };
    if edit.is_some()||export.is_some(){
        if mode.active || window.label()!="main" {return Err("Only the editor may grant access".into())}
        if let Some(v)=edit{flags["edit"]=json!(v)}
        if let Some(v)=export{flags["export"]=json!(v)}
        files::write_atomic(&rights,flags.to_string().as_bytes())?;
    }
    if let Some(value)=enabled {
        if mode.active || window.label()!="main" {return Err("Only the editor may grant access".into())}
        files::write_atomic(&access_file(&app)?,if value {b"true"} else {b"false"})?;
    }
    Ok(json!({"enabled":agent_enabled(&app),"edit":flags["edit"]==true,"export":flags["export"]==true,"active":mode.active,"mcp":mode.mcp,
      "exe":std::env::current_exe().map_err(|e|e.to_string())?}))
}
#[tauri::command]
async fn agent_read(app:AppHandle,mode:State<'_,AgentMode>)->Result<Value,String>{
    if !mode.active {return Err("Not an agent process".into())}
    if !mode.mcp{return Ok(json!({"argv":mode.args.lock().map_err(|_|"Busy")?.take()}))}
    tauri::async_runtime::spawn_blocking(move||{
        use std::io::{BufRead,Read};
        let mut line=String::new();
        let count=std::io::stdin().lock().take(4194305).read_line(&mut line).map_err(|e|e.to_string())?;
        if count>4194304{return Err("Request exceeds 4 MiB".into())}
        if count==0{return Ok(Value::Null)}
        let _=app;
        Ok(json!({"line":line}))
    }).await.map_err(|e|e.to_string())?
}
#[tauri::command]
fn agent_reply(app:AppHandle,mode:State<'_,AgentMode>,reply:Option<Value>,exit:Option<i32>)->Result<(),String>{
    use std::io::Write;
    if !mode.active{return Err("Not an agent process".into())}
    if let Some(v)=reply {
        let mut out=std::io::stdout().lock();
        writeln!(out,"{}",v).and_then(|_|out.flush()).map_err(|e|e.to_string())?;
    }
    if let Some(code)=exit {app.exit(code)}
    Ok(())
}
#[tauri::command]
fn export_job_log(path:String,recipe:String,width:u32,height:u32,source:String,engine:String,elapsed_ms:f64,ev:Option<f64>)->Result<(),String>{
    use std::io::Write;
    let src=PathBuf::from(path);
    if !src.is_file() || !src.extension().and_then(|v|v.to_str()).is_some_and(|e|matches!(e.to_ascii_lowercase().as_str(),"jpg"|"jpeg"|"png"|"tif"|"tiff")){
        return Err("Not a completed export".into())
    }
    let out=src.with_extension("joblog.jsonl");
    let record=json!({"source":PathBuf::from(source).file_name().unwrap_or_default().to_string_lossy(),"engine":engine,"elapsed_ms":elapsed_ms,"solved_ev":ev,"output":src.file_name().unwrap().to_string_lossy(),"width":width,"height":height,"recipe":recipe,"version":env!("CARGO_PKG_VERSION")});
    let mut f=std::fs::File::create_new(out).map_err(|e|e.to_string())?;
    writeln!(f,"{}",record).and_then(|_|f.sync_all()).map_err(|e|e.to_string())
}

#[cfg(windows)]
mod placement;

#[cfg(windows)]
fn fit_editor(window: &tauri::Window) -> tauri::Result<()> {
    if window.is_maximized()? || window.is_fullscreen()? || window.is_minimized()? {
        return Ok(());
    }
    let Some(monitor) = window.current_monitor()? else { return Ok(()) };
    let work = monitor.work_area();
    let pos = window.outer_position()?;
    let size = window.outer_size()?;
    let (x, w) = placement::fit_axis(pos.x, size.width, work.position.x, work.size.width);
    let (y, h) = placement::fit_axis(pos.y, size.height, work.position.y, work.size.height);
    if (w, h) != (size.width, size.height) {
        let inner = window.inner_size()?;
        window.set_size(tauri::PhysicalSize::new(
            w.saturating_sub(size.width.saturating_sub(inner.width)).max(1),
            h.saturating_sub(size.height.saturating_sub(inner.height)).max(1),
        ))?;
    }
    if (x, y) != (pos.x, pos.y) {
        window.set_position(tauri::PhysicalPosition::new(x, y))?;
    }
    Ok(())
}

pub fn run() {
    let mut ctx=tauri::generate_context!();
    let argv:Vec<_>=std::env::args().skip(1).collect();
    let mcp=argv.first().is_some_and(|s|s=="mcp");
    let cli=argv.first().is_some_and(|s|s=="cli");
    let headless=mcp||cli;
    if headless {
        let main=&mut ctx.config_mut().app.windows[0];
        main.visible=false;
        main.focus=false;
        main.skip_taskbar=true;
    }
    let mut builder = tauri::Builder::default().manage(ProfileImport::default()).manage(AgentMode{active:headless,mcp,args:Mutex::new(Some(argv.into_iter().skip(1).collect()))});

    // Single instance first, as the plugin requires: a second launch (a file
    // opened from the file manager) hands its paths to the running window.
    #[cfg(any(target_os = "linux", windows))]
    if !headless {
        builder = builder.plugin(tauri_plugin_single_instance::init(|app, argv, _cwd| {
            let paths = file_args(&argv);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.set_focus();
            }
            if !paths.is_empty() {
                let _ = app.emit("open-paths", paths);
            }
        }));
    }

    if !headless {
        // Ignore older profiles' decorated=true when restoring the custom title bar.
        use tauri_plugin_window_state::StateFlags;
        builder = builder.plugin(tauri_plugin_window_state::Builder::default()
            .with_state_flags(StateFlags::all() - StateFlags::DECORATIONS)
            .with_denylist(&["previous-profile"]).build());
        // Register after window-state so a saved off-screen position is repaired too.
        #[cfg(windows)]
        {
            builder = builder.plugin(tauri::plugin::Builder::<tauri::Wry>::new("editor-placement")
                .on_window_ready(|window| {
                    if window.label() == "main" {
                        if let Err(e) = fit_editor(&window) {
                            log::warn!("Cannot fit editor in desktop work area: {e}");
                        }
                    }
                }).build());
        }
    }
    let result=builder
        .plugin(
            tauri_plugin_log::Builder::new()
                .targets([
                    tauri_plugin_log::Target::new(tauri_plugin_log::TargetKind::Stderr),
                    tauri_plugin_log::Target::new(tauri_plugin_log::TargetKind::LogDir {
                        file_name: Some("spektralab".into()),
                    }),
                ])
                .max_file_size(4 * 1024 * 1024)
                .rotation_strategy(tauri_plugin_log::RotationStrategy::KeepSome(5))
                .level(log::LevelFilter::Info)
                .build(),
        )
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())

        .setup(move |app| {
            let handle = app.handle().clone();
            let sidecar_dir = app.path().app_data_dir()?.join("Sidecars");
            let host = HostManager::new(handle.clone());
            let argv: Vec<String> = std::env::args().collect();
            app.manage(AppState {
                watched: Mutex::new(None),
                trace: Mutex::new(workflow::Trace::new(app.path().app_data_dir()?,headless)),
                host: Arc::clone(&host),
                sidecars: files::SidecarStore { dir: sidecar_dir },
                launch_paths: Mutex::new(if headless{vec![]}else{file_args(&argv)}),
            });
            log::info!("FrameMatter {} starting on {}", app.package_info().version, std::env::consts::OS);
            tauri::async_runtime::spawn(async move { host.start().await });
            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::Destroyed = event {
                if window.label() == "main" {
                    let host = Arc::clone(&window.state::<AppState>().host);
                    tauri::async_runtime::block_on(async move { host.shutdown().await });
                    if let Ok(mut t)=window.state::<AppState>().trace.lock(){t.end()}
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            agent_settings,agent_read,agent_reply,export_job_log,
            previous_profile,return_profile,
            workflow::trace_settings, workflow::pair_read, workflow::workflow_open,workflow::workflow_save,
            host_request,
            frame_received,
            host_request_upload,
            host_state,
            host_diagnostics,
            host_restart,
            list_images,
            expand_paths,
            preset_disk_free,allow_card_hint,card_sidecar,preview_identity,project,sidecar_load,
            sidecar_save,
            sidecar_stamp,sidecar_path,
            sidecar_remove,
            store_read,
            store_write,
            take_launch_paths,
            path_exists,open_export,
            ensure_dir,
            maximize_hover,confirm_close,app_paths,
        ])
        .run(ctx);
    if let Err(error)=result {
        let message=format!("FrameMatter 无法启动。请检查 Microsoft Edge WebView2 运行时及应用文件是否完整。\nCheck the WebView2 runtime and application files.\n{error}");
        eprintln!("{message}");
        #[cfg(windows)]
        if !headless {
            #[link(name="user32")]
            unsafe extern "system" {
                fn MessageBoxW(window:isize,text:*const u16,title:*const u16,flags:u32)->i32;
            }
            let wide=|s:&str|s.encode_utf16().chain([0]).collect::<Vec<_>>();
            unsafe{MessageBoxW(0,wide(&message).as_ptr(),wide("FrameMatter").as_ptr(),0x10);}
        }
        std::process::exit(1);
    }
}
