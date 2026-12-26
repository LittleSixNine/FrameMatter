//! A single large editor reply can cross to WebView2 as a read-only mapping.
//! The existing packet remains available until this exact WebView acknowledges
//! its own copy. Fallback always uses the original bytes, never a second render.
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::Webview;
use tokio::sync::oneshot;
use webview2_com::Microsoft::Web::WebView2::Win32::{
    ICoreWebView2Environment12, ICoreWebView2_17, COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_ONLY,
};
use windows::core::{Interface, HSTRING, PWSTR};

struct Pending {
    ticket: String,
    ack: Option<oneshot::Sender<()>>,
}
static ACTIVE: Mutex<Option<Pending>> = Mutex::new(None);
const MIN_SIZE: usize = 8 << 20;
const MAX_SIZE: usize = 224 << 20;

struct Reservation;
impl Drop for Reservation {
    fn drop(&mut self) {
        if let Ok(mut active) = ACTIVE.lock() {
            *active = None;
        }
    }
}

pub fn acknowledge(ticket: &str) {
    if let Ok(mut active) = ACTIVE.lock() {
        if let Some(current) = active.as_mut().filter(|p| p.ticket == ticket) {
            if let Some(tx) = current.ack.take() {
                let _ = tx.send(());
            }
        }
    }
}

pub async fn deliver(view: Webview, ticket: String, data: Vec<u8>) -> Vec<u8> {
    if !(MIN_SIZE..=MAX_SIZE).contains(&data.len())
        || view.label() != "main"
        || ticket.len() != 36
        || !ticket.bytes().all(|c| c == b'-' || c.is_ascii_hexdigit())
    {
        return data;
    }
    let (ack, received) = oneshot::channel();
    {
        let Ok(mut active) = ACTIVE.lock() else {
            return data;
        };
        if active.is_some() {
            return data;
        }
        *active = Some(Pending {
            ticket: ticket.clone(),
            ack: Some(ack),
        });
    }
    let _reservation = Reservation;
    let data = Arc::new(data);
    let packet = Arc::clone(&data);
    let (posted, status) = oneshot::channel();
    // All COM calls and pointers stay on the WebView thread. Do not publish
    // outside the packaged app, including after an unexpected navigation.
    let scheduled = view.with_webview(move |platform| {
        let submit = || -> windows::core::Result<bool> {
            unsafe {
                let browser: ICoreWebView2_17 = platform.controller().CoreWebView2()?.cast()?;
                let mut url = PWSTR::null();
                browser.Source(&mut url)?;
                let url = webview2_com::take_pwstr(url);
                if !url.starts_with("http://tauri.localhost/")
                    && !url.starts_with("https://tauri.localhost/")
                {
                    return Ok(false);
                }
                let env: ICoreWebView2Environment12 = platform.environment().cast()?;
                let mapping = env.CreateSharedBuffer(packet.len() as u64)?;
                let mut bytes = std::ptr::null_mut();
                mapping.Buffer(&mut bytes)?;
                if bytes.is_null() {
                    return Ok(false);
                }
                // CreateSharedBuffer allocated exactly packet.len() writable bytes.
                std::ptr::copy_nonoverlapping(packet.as_ptr(), bytes, packet.len());
                let tag = HSTRING::from(
                    serde_json::json!({"frameTicket":ticket,"size":packet.len()}).to_string(),
                );
                browser.PostSharedBufferToScript(
                    &mapping,
                    COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_ONLY,
                    &tag,
                )?;
            }
            Ok(true)
        };
        let ok = submit().unwrap_or(false);
        drop(packet);
        let _ = posted.send(ok);
    });
    let delivered = scheduled.is_ok()
        && matches!(
            tokio::time::timeout(Duration::from_secs(2), status).await,
            Ok(Ok(true))
        )
        && matches!(
            tokio::time::timeout(Duration::from_millis(950), received).await,
            Ok(Ok(()))
        );
    if delivered {
        log::info!("editor pixels shared: {} bytes", data.len());
        vec![0] // acknowledgement; ordinary framed replies have >= 8 bytes
    } else {
        Arc::try_unwrap(data).unwrap_or_else(|packet| (*packet).clone())
    }
}
