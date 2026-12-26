//! Recycle a validated archived project. There is no permanent-delete fallback.
use std::path::PathBuf;
use windows::{
    core::HSTRING,
    Win32::{
        System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED},
        UI::Shell::{FileOperation, IFileOperation, IShellItem, SHCreateItemFromParsingName,
            FOFX_RECYCLEONDELETE, FOF_SILENT, FOF_WANTNUKEWARNING, FOF_NOERRORUI},
    },
};

pub fn send(path: PathBuf) -> Result<(),String> {
    if !path.is_absolute() { return Err("A local project path is required".into()) }
    // Shell operations need a single-threaded apartment. Never change the
    // apartment of a shared Tauri worker. Drop interfaces before uninitializing.
    std::thread::Builder::new().name("project-recycle".into()).spawn(move || {
        let name=HSTRING::from(path.as_os_str());
        // SAFETY: COM is initialized on this private thread. No COM object
        // crosses the thread boundary. The path lives through PerformOperations.
        unsafe {
            CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().map_err(|e|e.to_string())?;
            let run=|| -> windows::core::Result<bool> {
                let op:IFileOperation=CoCreateInstance(&FileOperation,None,CLSCTX_INPROC_SERVER)?;
                op.SetOperationFlags(FOFX_RECYCLEONDELETE | FOF_SILENT | FOF_WANTNUKEWARNING | FOF_NOERRORUI)?;
                let item:IShellItem=SHCreateItemFromParsingName(&name,None)?;
                op.DeleteItem(&item,None)?;
                op.PerformOperations()?;
                Ok(op.GetAnyOperationsAborted()?.as_bool())
            };
            let result=run();
            CoUninitialize();
            if result.map_err(|e|e.to_string())? || path.try_exists().map_err(|e|e.to_string())? {
                return Err("Project was not recycled".to_owned());
            }
        }
        Ok(())
    }).map_err(|e|e.to_string())?.join().map_err(|_|"Recycle operation failed".to_owned())?
}
