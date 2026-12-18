// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//! FrameMatter's Tauri core: the window, the engine host process, and the
//! narrow file commands the webview needs. Everything else — the interface,
//! the session, the menus — is the TypeScript app in `desktop/src`.

mod workflow;
pub mod files;
pub mod framing;
pub mod host;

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
        Ok((header, payload)) => {
            // Keep only what the webview reads: ok + result/error.
            let h = if header["ok"] == json!(true) {
                json!({"ok": true, "result": header["result"]})
            } else {
                json!({"ok": false, "error": header["error"]})
            };
            Response::new(framing::encode(&h, &payload))
        }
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
    state: State<'_, AppState>,
    method: String,
    params: Value,
    timeout_ms: Option<u64>,
) -> Result<Response, String> {
    let started=std::time::Instant::now();
    let reply = state.host.request(&method, params, Vec::new(), timeout_of(timeout_ms)).await;
    if let Ok(mut trace)=state.trace.lock(){trace.record(&method,started.elapsed().as_millis() as u64,&reply)}
    Ok(reply_bytes(reply))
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
    let reply = state.host.request(&method, params, payload.to_vec(), timeout).await;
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
fn list_images(dir: String) -> Result<Vec<files::Entry>, String> {
    files::list_images(&PathBuf::from(dir))
}

#[tauri::command]
fn expand_paths(paths: Vec<String>) -> Vec<files::Entry> {
    files::expand(&paths)
}

#[tauri::command]
fn sidecar_load(state: State<'_, AppState>, image: String) -> Option<Value> {
    state.sidecars.load(&PathBuf::from(image))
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
    Ok(std::fs::read(&p).ok().and_then(|b| serde_json::from_slice(&b).ok()))
}

#[tauri::command]
fn store_write(app: AppHandle, area: String, name: String, value: Value) -> Result<(), String> {
    let p = store_path(&app, &area, &name)?;
    files::write_atomic(&p, &serde_json::to_vec_pretty(&value).map_err(|e| e.to_string())?)
}

fn store_path(app: &AppHandle, area: &str, name: &str) -> Result<PathBuf, String> {
    let ok = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c)) && !s.starts_with('.');
    if area.trim_end_matches('.').eq_ignore_ascii_case("ApprovedApplications") || !ok(area) || !ok(name) {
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
fn agent_settings(window:tauri::WebviewWindow,app:AppHandle,mode:State<'_,AgentMode>,enabled:Option<bool>)->Result<Value,String>{
    if let Some(value)=enabled {
        if mode.active || window.label()!="main" {return Err("Only the editor may grant access".into())}
        files::write_atomic(&access_file(&app)?,if value {b"true"} else {b"false"})?;
    }
    Ok(json!({"enabled":agent_enabled(&app),"active":mode.active,"mcp":mode.mcp,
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
            workflow::trace_settings, workflow::pair_read, workflow::workflow_save,
            host_request,
            host_request_upload,
            host_state,
            host_diagnostics,
            host_restart,
            list_images,
            expand_paths,
            sidecar_load,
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
