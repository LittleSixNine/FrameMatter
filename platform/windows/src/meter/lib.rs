use windows::{
    Graphics::Imaging::{BitmapPixelFormat, SoftwareBitmap},
    Media::FaceAnalysis::FaceDetector, Security::Cryptography::CryptographicBuffer,
    Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
};

fn detect(pixels:&[u8], w:i32,h:i32, boxes:&mut [u32])->windows::core::Result<i32>{
    let detector=FaceDetector::CreateAsync()?.join()?;
    let buf=CryptographicBuffer::CreateFromByteArray(pixels)?;
    let bitmap=SoftwareBitmap::CreateCopyFromBuffer(&buf,BitmapPixelFormat::Gray8,w,h)?;
    let faces=detector.DetectFacesAsync(&bitmap)?.join()?;
    let n=faces.Size()?.min((boxes.len()/4) as u32);
    for i in 0..n {
        let r=faces.GetAt(i)?.FaceBox()?;
        let start=i as usize*4;
        boxes[start..start+4].copy_from_slice(&[r.X,r.Y,r.Width,r.Height]);
    }
    Ok(n as i32)
}

// Only the host supplies buffers. Never retain pixels or detections across frames.
#[no_mangle]
pub unsafe extern "C" fn fm_faces(data:*const u8,w:i32,h:i32,out:*mut u32,capacity:i32)->i32 {
    if data.is_null()||out.is_null()||w<=0||h<=0||w>2048||h>2048||capacity<=0||capacity>4096{return -1;}
    if let Err(err)=RoInitialize(RO_INIT_MULTITHREADED){return err.code().0}
    let result=std::panic::catch_unwind(||detect(std::slice::from_raw_parts(data,(w*h) as usize),w,h,
        std::slice::from_raw_parts_mut(out,(capacity*4) as usize)));
    RoUninitialize();
    result.map(|r|r.unwrap_or_else(|e|e.code().0)).unwrap_or(-1)
}
