//! The few Win32 calls tools need: job objects (a server's whole process tree ends
//! with it, even when the app crashes), the Recycle Bin, and PATH as currently saved in the registry.

use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr::null_mut;
use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

// MARK: Job objects

/// Every process in it is killed when it's terminated or closed (and when the app exits).
pub struct Job(HANDLE);

// SAFETY: a job handle may be used and closed from any thread.
unsafe impl Send for Job {}
unsafe impl Sync for Job {}

impl Job {
    // ponytail: a child may start a grandchild before it's assigned (a few ms window); spawn suspended if that bites.
    pub fn for_process(process: HANDLE) -> Option<Self> {
        use windows_sys::Win32::System::JobObjects::{
            AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation, SetInformationJobObject,
        };
        let job = unsafe { CreateJobObjectW(std::ptr::null(), std::ptr::null()) };
        if job.is_null() {
            return None;
        }
        let job = Self(job);
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = unsafe { std::mem::zeroed() };
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let size = size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32;
        let ok = unsafe {
            SetInformationJobObject(job.0, JobObjectExtendedLimitInformation, (&raw const info).cast(), size) != 0
                && AssignProcessToJobObject(job.0, process) != 0
        };
        ok.then_some(job)
    }

    pub fn terminate(&self) {
        unsafe { windows_sys::Win32::System::JobObjects::TerminateJobObject(self.0, 1) };
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        unsafe { CloseHandle(self.0) };
    }
}

// MARK: Recycle Bin

/// Moves a file or folder to the Recycle Bin. False if it couldn't.
pub fn recycle(path: &Path) -> bool {
    use windows_sys::Win32::UI::Shell::{
        FO_DELETE, FOF_ALLOWUNDO, FOF_NOCONFIRMATION, FOF_NOERRORUI, FOF_SILENT, SHFILEOPSTRUCTW, SHFileOperationW,
    };
    let mut from: Vec<u16> = path.as_os_str().encode_wide().collect();
    from.extend([0, 0]);
    let mut op: SHFILEOPSTRUCTW = unsafe { std::mem::zeroed() };
    op.wFunc = FO_DELETE;
    op.pFrom = from.as_ptr();
    op.fFlags = (FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI) as u16;
    unsafe { SHFileOperationW(&raw mut op) == 0 && op.fAnyOperationsAborted == 0 }
}

// MARK: PATH

/// PATH as saved now (machine, then user), expanded: a program installed after the app started is found
/// without restarting it. Windows' answer to the Mac's login-shell PATH.
pub fn saved_path() -> String {
    use windows_sys::Win32::System::Registry::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    [
        reg_string(HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment", "Path"),
        reg_string(HKEY_CURRENT_USER, "Environment", "Path"),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>()
    .join(";")
}

fn reg_string(root: windows_sys::Win32::System::Registry::HKEY, key: &str, value: &str) -> Option<String> {
    use windows_sys::Win32::System::Registry::{RRF_RT_REG_EXPAND_SZ, RRF_RT_REG_SZ, RegGetValueW};
    const MORE_DATA: u32 = 234;
    let (key, value) = (wide(key), wide(value));
    let mut buf = vec![0u16; 4096];
    for _ in 0..3 {
        let mut size = (buf.len() * 2) as u32;
        let status = unsafe {
            RegGetValueW(root, key.as_ptr(), value.as_ptr(), RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, null_mut(), buf.as_mut_ptr().cast(), &raw mut size)
        };
        match status {
            0 => {
                // Up to the first NUL: when expanding, what follows can be leftovers of the raw value.
                let text = &buf[..(size as usize / 2).min(buf.len())];
                let end = text.iter().position(|&c| c == 0).unwrap_or(text.len());
                return Some(String::from_utf16_lossy(&text[..end]));
            }
            MORE_DATA => buf = vec![0u16; size as usize / 2 + 256],
            _ => return None,
        }
    }
    None
}

#[cfg(test)]
mod tests {
    #[test]
    fn saved_path_is_clean() {
        let path = super::saved_path();
        assert!(path.to_ascii_lowercase().contains(r"\system32"), "{path}");
        assert!(!path.contains('\0'), "no NULs: {path:?}");
    }
}
