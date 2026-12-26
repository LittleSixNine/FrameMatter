//! HOST-PROTOCOL.md §1 framing, both directions:
//! `u32 LE header_len · u32 LE payload_len · JSON header · payload`.
//!
//! The same layout is reused for the reply the UI receives from
//! `host_request`, so pixels never pass through JSON: the webview gets one
//! `ArrayBuffer` and decodes it with `src/shared/framing.ts`.

use serde_json::Value;
use tokio::io::{AsyncRead, AsyncReadExt};

pub const MAX_HEADER_BYTES: u32 = 64 * 1024 * 1024;

// Keep the binary body outside the prefix when writing to the host. On
// replies reserve the final WebView buffer and align RGBA16 to two bytes.
// The extra whitespace is part of the JSON, never part of the pixels.
fn prefix(header: &Value, length: u32, web: bool) -> Vec<u8> {
    let mut json = serde_json::to_vec(header).expect("a serde_json::Value always serialises");
    if web && length > 0 && json.len() % 2 != 0 {
        json.push(b' ');
    }
    let mut out = Vec::with_capacity(8 + json.len() + if web { length as usize } else { 0 });
    out.extend_from_slice(&(json.len() as u32).to_le_bytes());
    out.extend_from_slice(&length.to_le_bytes());
    out.extend_from_slice(&json);
    out
}

pub fn request_prefix(header: &Value, length: u32) -> Vec<u8> {
    prefix(header, length, false)
}

pub fn encode(header: &Value, payload: &[u8]) -> Vec<u8> {
    let mut out = request_prefix(header, payload.len() as u32);
    out.extend_from_slice(payload);
    out
}

/// Split one complete frame held in memory (used for UI → core uploads).
pub fn decode_one(bytes: &[u8]) -> Result<(Value, &[u8]), String> {
    if bytes.len() < 8 {
        return Err("frame shorter than its length prefix".into());
    }
    let h = u32::from_le_bytes(bytes[0..4].try_into().unwrap()) as usize;
    let p = u32::from_le_bytes(bytes[4..8].try_into().unwrap()) as usize;
    if bytes.len() != 8 + h + p {
        return Err(format!("frame length mismatch: {} != 8 + {} + {}", bytes.len(), h, p));
    }
    let header: Value = serde_json::from_slice(&bytes[8..8 + h]).map_err(|e| e.to_string())?;
    Ok((header, &bytes[8 + h..]))
}

/// Read one frame from the host's stdout. `Ok(None)` is a clean EOF between
/// frames; EOF inside a frame is an error. Return the original header
/// for internal dispatch plus the already-framed, stripped web reply.
pub async fn read_web_reply<R: AsyncRead + Unpin>(r: &mut R) -> std::io::Result<Option<(Value, Vec<u8>)>> {
    let mut head = [0u8; 8];
    let mut got = 0;
    while got < 8 {
        let n = r.read(&mut head[got..]).await?;
        if n == 0 {
            return if got == 0 {
                Ok(None)
            } else {
                Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "EOF inside a frame header"))
            };
        }
        got += n;
    }
    let h = u32::from_le_bytes(head[0..4].try_into().unwrap());
    let p = u32::from_le_bytes(head[4..8].try_into().unwrap());
    if h > MAX_HEADER_BYTES {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, format!("header length {h} exceeds bound")));
    }
    let mut json = vec![0u8; h as usize];
    r.read_exact(&mut json).await?;
    let header: Value = serde_json::from_slice(&json)
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, format!("malformed JSON header: {e}")))?;
    if p > i32::MAX as u32 {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "payload exceeds WebView limit"));
    }
    let mut packet = if header.get("id").is_none() {
        Vec::new() // events only use their original header
    } else {
        let client = if header["ok"] == true {
            serde_json::json!({"ok": true, "result": header["result"]})
        } else {
            serde_json::json!({"ok": false, "error": header["error"]})
        };
        prefix(&client, p, true)
    };
    let offset = packet.len();
    packet.resize(offset + p as usize, 0);
    r.read_exact(&mut packet[offset..]).await?;
    Ok(Some((header, packet)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[tokio::test]
    async fn round_trip() {
        let a = encode(&json!({"id": 1, "ok": true, "result": {"x": "漢"}}), &[1, 2, 3]);
        let b = encode(&json!({"event": "log"}), &[]);
        let mut all = a.clone();
        all.extend_from_slice(&b);
        let mut r = &all[..];
        let (h1, p1) = read_web_reply(&mut r).await.unwrap().unwrap();
        assert_eq!(h1["result"]["x"], "漢");
        let (public, pixels) = decode_one(&p1).unwrap();
        assert_eq!(public, json!({"ok":true,"result":{"x":"漢"}}));
        assert_eq!(pixels, &[1, 2, 3]);
        assert_eq!((p1.len() - pixels.len()) % 2, 0);
        let (h2, p2) = read_web_reply(&mut r).await.unwrap().unwrap();
        assert_eq!(h2["event"], "log");
        assert!(p2.is_empty());
        assert!(read_web_reply(&mut r).await.unwrap().is_none());
        let (h, p) = decode_one(&a).unwrap();
        assert_eq!(h["id"], 1);
        assert_eq!(p, &[1, 2, 3]);
    }

    #[tokio::test]
    async fn web_reply_preserves_pixels_and_error_bodies() {
        for label in ["a", "ab", "中"] {
            let header = json!({"id": 7, "ok": true, "result": {"label":label}});
            let pixels = [0, 255, 10, 1, 13, 4, 8, 2];
            let mut frame = request_prefix(&header, pixels.len() as u32);
            frame.extend_from_slice(&pixels);
            let mut r = frame.as_slice();
            let (internal, packet) = read_web_reply(&mut r).await.unwrap().unwrap();
            let (public, data) = decode_one(&packet).unwrap();
            assert_eq!(internal, header);
            assert_eq!(public, json!({"ok":true,"result":{"label":label}}));
            assert_eq!(data, pixels);
            assert_eq!((packet.len() - data.len()) % 2, 0);
        }
        let frame = encode(&json!({"id":4,"ok":false,"error":{"code":"cancelled"}}), &[]);
        let mut r = frame.as_slice();
        let (_, packet) = read_web_reply(&mut r).await.unwrap().unwrap();
        assert_eq!(decode_one(&packet).unwrap().0, json!({"ok":false,"error":{"code":"cancelled"}}));
    }

    #[tokio::test]
    async fn truncated_frame_is_an_error() {
        let a = encode(&json!({"id": 1}), &[1, 2, 3]);
        let mut r = &a[..a.len() - 1];
        assert!(read_web_reply(&mut r).await.is_err());
    }
}
