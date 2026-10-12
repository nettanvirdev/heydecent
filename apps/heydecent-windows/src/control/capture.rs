//! The screen for the brain (ScreenCapture.swift): the primary monitor (the one the overlay covers) through
//! GDI, downscaled to what the API takes without shrinking it again, the user's loop drawn in and a sharp
//! close-up of what they circled, JPEG through WIC. The overlay windows are excluded from capture
//! (WDA_EXCLUDEFROMCAPTURE), so nothing needs hiding first.

use super::snap::{self, Rect};
use super::{apps, wic};
use crate::brain::Shot;
use std::ptr::null_mut;
use std::sync::Arc;
use windows_sys::Win32::Foundation::POINT;
use windows_sys::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BS_SOLID, BitBlt, CAPTUREBLT, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS, DeleteDC,
    DeleteObject, ExtCreatePen, GdiFlush, GetDC, GetStockObject, HALFTONE, HBITMAP, HDC, HGDIOBJ, LOGBRUSH, NULL_BRUSH, PS_ENDCAP_ROUND,
    PS_GEOMETRIC, PS_JOIN_ROUND, PS_SOLID, Polyline, ReleaseDC, SRCCOPY, SelectObject, SetBrushOrgEx, SetStretchBltMode, StretchDIBits,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{GetCursorPos, GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN};

/// Longest side of the image sent to the brain: sharp enough for small icons and text, under the size the
/// API would scale down again.
pub const MAX_SIDE: f64 = 1280.0;
/// The API shrinks images over about 1.15 megapixels, which would throw the brain's coordinates off.
pub const MAX_PIXELS: f64 = 1_150_000.0;

/// The raw capture, taken the moment the talk keys go down (so it's ready when they come up).
pub struct Raw {
    /// Top-down BGRA (alpha unused), `width`×`height` physical pixels.
    pub pixels: Vec<u8>,
    pub width: u32,
    pub height: u32,
    /// Mouse in physical pixels from the primary monitor's top-left.
    pub mouse: (i32, i32),
    pub front_app: Option<String>,
    /// The overlay's DPI scale (physical pixels per overlay unit).
    pub scale: f64,
}

/// The primary monitor in physical pixels (the app is per-monitor DPI aware).
pub fn screen_size() -> (u32, u32) {
    unsafe { (GetSystemMetrics(SM_CXSCREEN).max(1) as u32, GetSystemMetrics(SM_CYSCREEN).max(1) as u32) }
}

/// Screenshot pixels → physical screen pixels.
pub fn to_screen(shot: &Shot, (x, y): (f64, f64)) -> (i32, i32) {
    let (w, h) = screen_size();
    let kx = f64::from(w) / f64::from(shot.pixel_width.max(1));
    let ky = f64::from(h) / f64::from(shot.pixel_height.max(1));
    ((x * kx).round() as i32, (y * ky).round() as i32)
}

/// Physical screen pixels → screenshot pixels.
pub fn to_shot(shot: &Shot, r: Rect) -> Rect {
    let (w, h) = screen_size();
    let kx = f64::from(shot.pixel_width) / f64::from(w);
    let ky = f64::from(shot.pixel_height) / f64::from(h);
    Rect::new(r.x * kx, r.y * ky, r.w * kx, r.h * ky)
}

/// A GDI memory DC holding a top-down 32-bit DIB.
struct Dib {
    dc: HDC,
    bitmap: HBITMAP,
    old: HGDIOBJ,
    bits: *mut u8,
    width: u32,
    height: u32,
}

fn info(width: u32, height: u32) -> BITMAPINFO {
    let mut bmi: BITMAPINFO = unsafe { std::mem::zeroed() };
    bmi.bmiHeader = BITMAPINFOHEADER {
        biSize: size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: width as i32,
        biHeight: -(height as i32),
        biPlanes: 1,
        biBitCount: 32,
        biCompression: BI_RGB,
        ..unsafe { std::mem::zeroed() }
    };
    bmi
}

impl Dib {
    fn new(width: u32, height: u32) -> Option<Self> {
        unsafe {
            let dc = CreateCompatibleDC(null_mut());
            if dc.is_null() {
                return None;
            }
            let mut bits = null_mut();
            let bitmap = CreateDIBSection(dc, &info(width, height), DIB_RGB_COLORS, &mut bits, null_mut(), 0);
            if bitmap.is_null() || bits.is_null() {
                DeleteDC(dc);
                return None;
            }
            let old = SelectObject(dc, bitmap);
            Some(Self { dc, bitmap, old, bits: bits.cast(), width, height })
        }
    }

    fn pixels(&self) -> &[u8] {
        unsafe {
            GdiFlush();
            std::slice::from_raw_parts(self.bits, (self.width * self.height * 4) as usize)
        }
    }

    /// Draws `src` (top-down BGRA) into the whole DIB, smoothly scaled.
    fn stretch(&self, src: &[u8], width: u32, height: u32) -> bool {
        unsafe {
            SetStretchBltMode(self.dc, HALFTONE);
            SetBrushOrgEx(self.dc, 0, 0, null_mut());
            let bmi = info(width, height);
            let (dw, dh, sw, sh) = (self.width as i32, self.height as i32, width as i32, height as i32);
            StretchDIBits(self.dc, 0, 0, dw, dh, 0, 0, sw, sh, src.as_ptr().cast(), &bmi, DIB_RGB_COLORS, SRCCOPY) != 0
        }
    }
}

impl Drop for Dib {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.old);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

/// `src` (top-down BGRA) smoothly scaled to `dw`×`dh`.
pub(crate) fn resize(src: &[u8], sw: u32, sh: u32, dw: u32, dh: u32) -> Option<Vec<u8>> {
    let dib = Dib::new(dw, dh)?;
    dib.stretch(src, sw, sh).then(|| dib.pixels().to_vec())
}

/// Captures the primary monitor as it looks now. `scale` is the overlay's DPI scale.
pub fn grab(scale: f64) -> Option<Raw> {
    let (width, height) = screen_size();
    let dib = Dib::new(width, height)?;
    let copied = unsafe {
        let screen = GetDC(null_mut());
        // CAPTUREBLT: layered windows (menus, tooltips) too.
        let ok = BitBlt(dib.dc, 0, 0, width as i32, height as i32, screen, 0, 0, SRCCOPY | CAPTUREBLT) != 0;
        ReleaseDC(null_mut(), screen);
        ok
    };
    if !copied {
        return None;
    }
    let mut mouse = POINT { x: 0, y: 0 };
    unsafe { GetCursorPos(&mut mouse) };
    let front_app = apps::front_window().and_then(apps::window_app_name);
    Some(Raw { pixels: dib.pixels().to_vec(), width, height, mouse: (mouse.x, mouse.y), front_app, scale })
}

/// The size the brain gets: 1280 on the long side, under the API's pixel budget.
pub fn shot_size(width: u32, height: u32) -> (u32, u32) {
    let (fw, fh) = (f64::from(width), f64::from(height));
    let landscape = fw >= fh;
    let mut w = (if landscape { MAX_SIDE } else { MAX_SIDE * fw / fh }).round();
    let mut h = (if landscape { MAX_SIDE * fh / fw } else { MAX_SIDE }).round();
    if w * h > MAX_PIXELS {
        let k = (MAX_PIXELS / (w * h)).sqrt();
        (w, h) = ((w * k).floor(), (h * k).floor());
    }
    (w.max(1.0) as u32, h.max(1.0) as u32)
}

/// Downscales the capture for the brain, draws the user's loop (overlay points) on it, cuts a full-resolution
/// close-up of the loop's area, and starts reading its words (for snapping marks).
pub fn finalize(raw: Raw, loop_points: &[(f64, f64)]) -> Option<Shot> {
    let (fw, fh) = (f64::from(raw.width), f64::from(raw.height));
    let (w, h) = shot_size(raw.width, raw.height);
    let small = Dib::new(w, h)?;
    if !small.stretch(&raw.pixels, raw.width, raw.height) {
        return None;
    }
    let scale = if raw.scale > 0.0 { raw.scale } else { 1.0 };
    let has_loop = loop_points.len() > 3;
    if has_loop {
        let (sx, sy) = (scale * f64::from(w) / fw, scale * f64::from(h) / fh);
        let mut points: Vec<POINT> = loop_points.iter().map(|p| POINT { x: (p.0 * sx).round() as i32, y: (p.1 * sy).round() as i32 }).collect();
        points.push(points[0]);
        unsafe {
            // rgb(41, 115, 255), as COLORREF 0x00BBGGRR
            let brush = LOGBRUSH { lbStyle: BS_SOLID, lbColor: 0x00FF_7329, lbHatch: 0 };
            let width = (f64::from(w) / 300.0).max(4.0) as u32;
            let pen = ExtCreatePen((PS_GEOMETRIC | PS_SOLID | PS_ENDCAP_ROUND | PS_JOIN_ROUND) as u32, width, &brush, 0, std::ptr::null());
            let old_pen = SelectObject(small.dc, pen);
            let old_brush = SelectObject(small.dc, GetStockObject(NULL_BRUSH));
            Polyline(small.dc, points.as_ptr(), points.len() as i32);
            SelectObject(small.dc, old_brush);
            SelectObject(small.dc, old_pen);
            DeleteObject(pen);
        }
    }
    let jpeg = wic::jpeg(small.pixels(), w, h, 0.72)?;
    drop(small);

    // Close-up: the loop's bounds plus a margin (overlay points), at full resolution (capped at 1280 px).
    let close_up = if has_loop { close_up(&raw, loop_points, scale) } else { None };

    let (mx, my) = (f64::from(raw.mouse.0), f64::from(raw.mouse.1));
    let inside = mx >= 0.0 && my >= 0.0 && mx <= fw && my <= fh;
    let shot = Shot {
        jpeg: Arc::new(jpeg),
        close_up: close_up.map(Arc::new),
        pixel_width: w,
        pixel_height: h,
        mouse: inside.then(|| (mx * f64::from(w) / fw, my * f64::from(h) / fh)),
        front_app: raw.front_app,
        can_point: true,
        bounds: (0.0, 0.0, fw / scale, fh / scale),
    };
    snap::read_in_background(&shot, raw.pixels, raw.width, raw.height);
    Some(shot)
}

fn close_up(raw: &Raw, loop_points: &[(f64, f64)], scale: f64) -> Option<Vec<u8>> {
    let (min_x, max_x) = loop_points.iter().fold((f64::MAX, f64::MIN), |(a, b), p| (a.min(p.0), b.max(p.0)));
    let (min_y, max_y) = loop_points.iter().fold((f64::MAX, f64::MIN), |(a, b), p| (a.min(p.1), b.max(p.1)));
    let mut b = Rect::from_edges(min_x, min_y, max_x, max_y);
    let pad = (b.w.max(b.h) * 0.18).max(24.0);
    b = b.inset(-pad, -pad);
    if b.w < 160.0 {
        b = b.inset(-(160.0 - b.w) / 2.0, 0.0);
    }
    if b.h < 120.0 {
        b = b.inset(0.0, -(120.0 - b.h) / 2.0);
    }
    let frame = Rect::new(0.0, 0.0, f64::from(raw.width) / scale, f64::from(raw.height) / scale);
    let b = b.intersection(&frame)?;
    let x0 = ((b.x * scale).floor() as u32).min(raw.width);
    let y0 = ((b.y * scale).floor() as u32).min(raw.height);
    let x1 = ((b.max_x() * scale).ceil() as u32).min(raw.width);
    let y1 = ((b.max_y() * scale).ceil() as u32).min(raw.height);
    let (cw, ch) = (x1.checked_sub(x0)?, y1.checked_sub(y0)?);
    if cw == 0 || ch == 0 {
        return None;
    }
    let mut cut = Vec::with_capacity((cw * ch * 4) as usize);
    for row in y0..y1 {
        let start = ((row * raw.width + x0) * 4) as usize;
        cut.extend_from_slice(&raw.pixels[start..start + (cw * 4) as usize]);
    }
    let long = cw.max(ch);
    if f64::from(long) > MAX_SIDE {
        let k = MAX_SIDE / f64::from(long);
        let (sw, sh) = (((f64::from(cw) * k) as u32).max(1), ((f64::from(ch) * k) as u32).max(1));
        let scaled = resize(&cut, cw, ch, sw, sh)?;
        wic::jpeg(&scaled, sw, sh, 0.8)
    } else {
        wic::jpeg(&cut, cw, ch, 0.8)
    }
}

/// Captures the primary monitor and gets it ready for the brain.
pub fn shot(scale: f64, loop_points: &[(f64, f64)]) -> Option<Shot> {
    finalize(grab(scale)?, loop_points)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::time::Instant;

    /// Black text on white, drawn with GDI (`text` at 20,20 in a 480×90 image), as BGRA.
    pub(crate) fn text_image(text: &str) -> (u32, u32, Vec<u8>) {
        use windows_sys::Win32::Graphics::Gdi::{CreateFontW, PatBlt, SetBkMode, TRANSPARENT, TextOutW, WHITENESS};
        let (w, h) = (480, 90);
        let dib = Dib::new(w, h).unwrap();
        let face: Vec<u16> = "Segoe UI\0".encode_utf16().collect();
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            PatBlt(dib.dc, 0, 0, w as i32, h as i32, WHITENESS);
            let font = CreateFontW(40, 0, 0, 0, 400, 0, 0, 0, 0, 0, 0, 5, 0, face.as_ptr());
            let old = SelectObject(dib.dc, font);
            SetBkMode(dib.dc, TRANSPARENT as i32);
            TextOutW(dib.dc, 20, 20, wide.as_ptr(), wide.len() as i32);
            SelectObject(dib.dc, old);
            DeleteObject(font);
        }
        (w, h, dib.pixels().to_vec())
    }

    fn raw(width: u32, height: u32, scale: f64) -> Raw {
        Raw { pixels: vec![0xEE; (width * height * 4) as usize], width, height, mouse: (960, 540), front_app: Some("Notepad".into()), scale }
    }

    #[test]
    fn sizes_like_the_mac() {
        assert_eq!(shot_size(1920, 1080), (1280, 720));
        assert_eq!(shot_size(3840, 2160), (1280, 720));
        assert_eq!(shot_size(1080, 1920), (720, 1280));
        // 4:3 at 1280 is 1.23 MP: shrunk under the budget
        let (w, h) = shot_size(1600, 1200);
        assert!(f64::from(w * h) <= MAX_PIXELS && w > h, "{w}×{h}");
    }

    #[test]
    fn a_loop_is_drawn_and_cut_out_sharp() {
        let start = Instant::now();
        let ring: Vec<(f64, f64)> = (0..24).map(|i| f64::from(i) * std::f64::consts::TAU / 24.0).map(|a| (400.0 + 60.0 * a.cos(), 300.0 + 40.0 * a.sin())).collect();
        let shot = finalize(raw(1920, 1080, 1.5), &ring).unwrap();
        assert!(shot.pixel_width == 1280 && shot.pixel_height == 720 && shot.can_point && shot.front_app.as_deref() == Some("Notepad"));
        assert_eq!(shot.bounds, (0.0, 0.0, 1280.0, 720.0));
        assert_eq!(shot.mouse, Some((640.0, 360.0)));
        assert!(shot.jpeg.starts_with(&[0xFF, 0xD8]) && shot.jpeg.len() > 1000);
        let close = shot.close_up.as_ref().expect("close-up");
        let (cw, ch, _) = wic::decode(close).unwrap();
        // the loop's 120×80 points, padded to 168×128 (24 each side), at 1.5 px per point
        assert!(cw == 252 && ch == 192, "{cw}×{ch}");
        // the loop is in the picture: decode and look for its blue
        let (_, _, px) = wic::decode(&shot.jpeg).unwrap();
        let blue = |x: u32, y: u32| {
            let i = ((y * 1280 + x) * 4) as usize;
            px[i] > 200 && px[i + 2] < 120
        };
        // the ring's rightmost point, (460, 300) points = (690, 450) px at 1.5 = (460, 300) in the 1280 shot
        assert!((455..466).any(|x| blue(x, 300)), "blue ring drawn");
        assert!(!blue(640, 360));
        let no_loop = finalize(raw(1920, 1080, 1.0), &[]).unwrap();
        assert!(no_loop.close_up.is_none() && no_loop.bounds.2 == 1920.0);
        eprintln!("finalize ×2 (synthetic 1080p): {} ms", start.elapsed().as_millis());
    }

    /// Reads the real screen (nothing is saved or shown): run with --ignored to measure.
    #[test]
    #[ignore]
    fn capture_speed() {
        for _ in 0..2 {
            let t = Instant::now();
            let raw = grab(1.0).unwrap();
            let grabbed = t.elapsed();
            let (w, h) = (raw.width, raw.height);
            let shot = finalize(raw, &[]).unwrap();
            eprintln!(
                "capture {w}×{h}: grab {} ms, downscale+JPEG {} ms, total {} ms, {} KB",
                grabbed.as_millis(),
                (t.elapsed() - grabbed).as_millis(),
                t.elapsed().as_millis(),
                shot.jpeg.len() / 1024
            );
            let t = Instant::now();
            while snap::words(&shot).is_none() && t.elapsed().as_secs() < 10 {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            eprintln!("  words read (OCR, in the background) {} ms later: {}", t.elapsed().as_millis(), snap::words(&shot).map_or(0, |w| w.len()));
        }
    }
}
