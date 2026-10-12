//! Images through WIC (Windows Imaging Component): JPEG for screenshots, and reading, resizing and saving
//! images for win__convert.

use std::path::Path;
use windows::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
use windows::Win32::Graphics::Imaging::{
    CLSID_WICImagingFactory, GUID_ContainerFormatBmp, GUID_ContainerFormatGif, GUID_ContainerFormatHeif, GUID_ContainerFormatJpeg,
    GUID_ContainerFormatPng, GUID_ContainerFormatTiff, GUID_WICPixelFormat8bppIndexed, GUID_WICPixelFormat32bppBGR,
    GUID_WICPixelFormat32bppBGRA, IWICBitmapSource, IWICImagingFactory, IWICStream, WICBitmapDitherTypeNone, WICBitmapEncoderNoCache,
    WICBitmapInterpolationModeHighQualityCubic, WICBitmapPaletteTypeCustom, WICBitmapPaletteTypeMedianCut, WICDecodeMetadataCacheOnDemand,
};
use windows::Win32::System::Com::StructuredStorage::{IPropertyBag2, PROPBAG2};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, STREAM_SEEK_CUR};
use windows::Win32::System::Variant::VARIANT;
use windows::core::{GUID, HSTRING, Interface, PWSTR, Result, w};

fn factory() -> Result<IWICImagingFactory> {
    super::com();
    unsafe { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER) }
}

/// The container for a format name ("jpg", "png"…).
pub fn container(format: &str) -> Option<GUID> {
    Some(match format {
        "png" => GUID_ContainerFormatPng,
        "jpg" | "jpeg" => GUID_ContainerFormatJpeg,
        "tif" | "tiff" => GUID_ContainerFormatTiff,
        "gif" => GUID_ContainerFormatGif,
        "bmp" => GUID_ContainerFormatBmp,
        "heic" | "heif" => GUID_ContainerFormatHeif,
        _ => return None,
    })
}

/// Encodes `source` into `stream`. Converts to what the format takes (24-bit for JPEG, a palette for GIF).
fn encode(f: &IWICImagingFactory, source: &IWICBitmapSource, container: &GUID, quality: Option<f32>, stream: &IWICStream) -> Result<()> {
    unsafe {
        let encoder = f.CreateEncoder(container, std::ptr::null())?;
        encoder.Initialize(stream, WICBitmapEncoderNoCache)?;
        let (mut frame, mut bag) = (None, None::<IPropertyBag2>);
        encoder.CreateNewFrame(&mut frame, &mut bag)?;
        let frame = frame.ok_or_else(windows::core::Error::empty)?;
        if let (Some(q), Some(bag)) = (quality, &bag) {
            let option = PROPBAG2 { pstrName: PWSTR(w!("ImageQuality").as_ptr().cast_mut()), ..Default::default() };
            bag.Write(1, &option, &VARIANT::from(q)).ok();
        }
        frame.Initialize(bag.as_ref())?;
        let (mut w, mut h) = (0, 0);
        source.GetSize(&mut w, &mut h)?;
        frame.SetSize(w, h)?;
        let original = source.GetPixelFormat()?;
        let mut format = original;
        frame.SetPixelFormat(&mut format)?;
        if format == original {
            frame.WriteSource(source, std::ptr::null())?;
        } else {
            let converter = f.CreateFormatConverter()?;
            let palette = if format == GUID_WICPixelFormat8bppIndexed {
                let p = f.CreatePalette()?;
                p.InitializeFromBitmap(source, 256, false)?;
                frame.SetPalette(&p)?;
                Some(p)
            } else {
                None
            };
            let kind = if palette.is_some() { WICBitmapPaletteTypeCustom } else { WICBitmapPaletteTypeMedianCut };
            converter.Initialize(source, &format, WICBitmapDitherTypeNone, palette.as_ref(), 0.0, kind)?;
            frame.WriteSource(&converter, std::ptr::null())?;
        }
        frame.Commit()?;
        encoder.Commit()
    }
}

/// Encodes to bytes in memory.
fn encode_to_vec(f: &IWICImagingFactory, source: &IWICBitmapSource, container: &GUID, quality: Option<f32>) -> Option<Vec<u8>> {
    let (mut w, mut h) = (0, 0);
    unsafe { source.GetSize(&mut w, &mut h) }.ok()?;
    // Room for the worst case (an uncompressed image plus headers); untouched pages are never committed.
    let mut buffer = vec![0u8; (w as usize * h as usize * 4) + 65_536];
    let used = unsafe {
        let stream = f.CreateStream().ok()?;
        // WIC writes into this memory (the binding takes &[u8]): hand it a pointer from a mutable borrow.
        stream.InitializeFromMemory(std::slice::from_raw_parts(buffer.as_mut_ptr(), buffer.len())).ok()?;
        encode(f, source, container, quality, &stream).ok()?;
        let mut used = 0u64;
        stream.Seek(0, STREAM_SEEK_CUR, Some(&mut used)).ok()?;
        used
    };
    buffer.truncate(used as usize);
    buffer.shrink_to_fit();
    Some(buffer)
}

/// Top-down BGRA (alpha ignored) → JPEG bytes.
pub fn jpeg(bgra: &[u8], width: u32, height: u32, quality: f32) -> Option<Vec<u8>> {
    let f = factory().ok()?;
    let bitmap = unsafe { f.CreateBitmapFromMemory(width, height, &GUID_WICPixelFormat32bppBGR, width * 4, bgra) }.ok()?;
    encode_to_vec(&f, &bitmap.cast().ok()?, &GUID_ContainerFormatJpeg, Some(quality))
}

/// An image file's first frame, decoded, and its size.
pub fn load(path: &Path) -> Option<(IWICBitmapSource, u32, u32)> {
    let f = factory().ok()?;
    unsafe {
        let decoder = f.CreateDecoderFromFilename(&HSTRING::from(path.as_os_str()), None, GENERIC_READ, WICDecodeMetadataCacheOnDemand).ok()?;
        let frame: IWICBitmapSource = decoder.GetFrame(0).ok()?.cast().ok()?;
        let (mut w, mut h) = (0, 0);
        frame.GetSize(&mut w, &mut h).ok()?;
        Some((frame, w, h))
    }
}

/// `source` at exactly `width` × `height` pixels.
pub fn resized(source: &IWICBitmapSource, width: u32, height: u32) -> Option<IWICBitmapSource> {
    let f = factory().ok()?;
    unsafe {
        let scaler = f.CreateBitmapScaler().ok()?;
        scaler.Initialize(source, width, height, WICBitmapInterpolationModeHighQualityCubic).ok()?;
        scaler.cast().ok()
    }
}

/// Saves `source` as a new file in the given container.
pub fn save(source: &IWICBitmapSource, path: &Path, container: &GUID, quality: Option<f32>) -> bool {
    let Ok(f) = factory() else { return false };
    let ok = unsafe {
        f.CreateStream().and_then(|stream| {
            stream.InitializeFromFilename(&HSTRING::from(path.as_os_str()), GENERIC_WRITE.0)?;
            encode(&f, source, container, quality, &stream)
        })
    };
    if ok.is_err() {
        std::fs::remove_file(path).ok();
    }
    ok.is_ok()
}

/// `source` as JPEG bytes (for PDF pages).
pub fn to_jpeg(source: &IWICBitmapSource, quality: f32) -> Option<Vec<u8>> {
    encode_to_vec(&factory().ok()?, source, &GUID_ContainerFormatJpeg, Some(quality))
}

/// Encoded image bytes → width, height and top-down BGRA.
pub fn decode(bytes: &[u8]) -> Option<(u32, u32, Vec<u8>)> {
    let f = factory().ok()?;
    unsafe {
        let stream = f.CreateStream().ok()?;
        stream.InitializeFromMemory(bytes).ok()?;
        let decoder = f.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnDemand).ok()?;
        let frame = decoder.GetFrame(0).ok()?;
        let converter = f.CreateFormatConverter().ok()?;
        converter.Initialize(&frame, &GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeMedianCut).ok()?;
        let (mut w, mut h) = (0, 0);
        converter.GetSize(&mut w, &mut h).ok()?;
        let mut pixels = vec![0u8; (w * h * 4) as usize];
        converter.CopyPixels(std::ptr::null(), w * 4, &mut pixels).ok()?;
        Some((w, h, pixels))
    }
}

/// A BGRA buffer as an image source (tests make files from it).
pub fn from_bgra(bgra: &[u8], width: u32, height: u32) -> Option<IWICBitmapSource> {
    let f = factory().ok()?;
    unsafe { f.CreateBitmapFromMemory(width, height, &GUID_WICPixelFormat32bppBGRA, width * 4, bgra) }.ok()?.cast().ok()
}
