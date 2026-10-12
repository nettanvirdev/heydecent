//! Secrets in Windows Credential Manager (KeyStore.swift; the Mac keeps them in the Keychain), never in
//! settings or on disk in plain text. API keys: one generic credential per provider, service
//! `com.heydecent.api-keys`, account = provider id. Other services (tool secrets) use `get`/`set`/`delete`.

use std::collections::HashMap;
use std::sync::Mutex;

#[cfg(not(test))]
pub const SERVICE: &str = "com.heydecent.api-keys";
/// Tests never see the real keys (so they always talk to the mock).
#[cfg(test)]
pub const SERVICE: &str = "com.heydecent.api-keys.test";

/// Keys read so far (None = known missing), so the credential store is read once per provider.
static CACHE: Mutex<Option<HashMap<String, Option<String>>>> = Mutex::new(None);

/// The saved API key for a provider, or None. Cached after the first read.
pub fn key(provider: &str) -> Option<String> {
    let mut cache = CACHE.lock().unwrap();
    cache.get_or_insert_with(HashMap::new).entry(provider.to_owned()).or_insert_with(|| get(SERVICE, provider).filter(|k| !k.is_empty())).clone()
}

pub fn has_key(provider: &str) -> bool {
    key(provider).is_some()
}

/// Last four characters of the saved key, for "••••abcd" labels.
pub fn hint(provider: &str) -> Option<String> {
    key(provider).map(|k| k.chars().rev().take(4).collect::<Vec<_>>().into_iter().rev().collect())
}

pub fn save_key(provider: &str, raw: &str) -> Result<(), String> {
    let key = raw.trim();
    if key.is_empty() {
        return Err("The key is empty.".into());
    }
    set(SERVICE, provider, key)?;
    CACHE.lock().unwrap().get_or_insert_with(HashMap::new).insert(provider.to_owned(), Some(key.to_owned()));
    Ok(())
}

pub fn remove_key(provider: &str) -> Result<(), String> {
    delete(SERVICE, provider)?;
    CACHE.lock().unwrap().get_or_insert_with(HashMap::new).insert(provider.to_owned(), None);
    Ok(())
}

#[cfg(windows)]
pub use win::{delete, get, set};

#[cfg(windows)]
mod win {
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{ERROR_NOT_FOUND, FILETIME, GetLastError};
    use windows_sys::Win32::Security::Credentials::{
        CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW, CredWriteW,
    };

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(Some(0)).collect()
    }

    /// One Credential Manager call at a time: concurrent writes from one process can lose each other.
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn locked() -> std::sync::MutexGuard<'static, ()> {
        LOCK.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// "account.service", the target name the keyring crate uses too.
    fn target(service: &str, account: &str) -> Vec<u16> {
        wide(&format!("{account}.{service}"))
    }

    pub fn get(service: &str, account: &str) -> Option<String> {
        let _lock = locked();
        let target = target(service, account);
        let mut cred: *mut CREDENTIALW = null_mut();
        // SAFETY: `target` is NUL-terminated; on success `cred` points at a block we free with CredFree.
        unsafe {
            if CredReadW(target.as_ptr(), CRED_TYPE_GENERIC, 0, &mut cred) == 0 {
                return None;
            }
            let c = &*cred;
            let blob = if c.CredentialBlob.is_null() { &[][..] } else { std::slice::from_raw_parts(c.CredentialBlob, c.CredentialBlobSize as usize) };
            let secret = String::from_utf8(blob.to_vec()).ok();
            CredFree(cred as *const _);
            secret
        }
    }

    /// Stores `secret` (UTF-8, at most 2560 bytes) under `account`, replacing what was there.
    pub fn set(service: &str, account: &str, secret: &str) -> Result<(), String> {
        let _lock = locked();
        let mut target = target(service, account);
        let mut user = wide(account);
        let cred = CREDENTIALW {
            Flags: 0,
            Type: CRED_TYPE_GENERIC,
            TargetName: target.as_mut_ptr(),
            Comment: null_mut(),
            LastWritten: FILETIME { dwLowDateTime: 0, dwHighDateTime: 0 },
            CredentialBlobSize: secret.len() as u32,
            CredentialBlob: secret.as_ptr() as *mut u8,
            Persist: CRED_PERSIST_LOCAL_MACHINE,
            AttributeCount: 0,
            Attributes: null_mut(),
            TargetAlias: null_mut(),
            UserName: user.as_mut_ptr(),
        };
        // SAFETY: every pointer in `cred` outlives the call; CredWriteW copies what it keeps.
        if unsafe { CredWriteW(&cred, 0) } == 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
        Ok(())
    }

    /// Removes the credential; a missing one is fine.
    pub fn delete(service: &str, account: &str) -> Result<(), String> {
        let _lock = locked();
        let target = target(service, account);
        // SAFETY: `target` is NUL-terminated.
        if unsafe { CredDeleteW(target.as_ptr(), CRED_TYPE_GENERIC, 0) } == 0 && unsafe { GetLastError() } != ERROR_NOT_FOUND {
            return Err(std::io::Error::last_os_error().to_string());
        }
        Ok(())
    }
}

#[cfg(not(windows))]
pub fn get(_: &str, _: &str) -> Option<String> {
    None
}
#[cfg(not(windows))]
pub fn set(_: &str, _: &str, _: &str) -> Result<(), String> {
    Err("No credential store on this platform.".into())
}
#[cfg(not(windows))]
pub fn delete(_: &str, _: &str) -> Result<(), String> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn credential_round_trip() {
        let service = format!("com.heydecent.selftest.{}", super::super::new_id());
        set(&service, "anthropic", "sk-ant-selftest-first-1234").unwrap();
        assert_eq!(get(&service, "anthropic").as_deref(), Some("sk-ant-selftest-first-1234"));
        set(&service, "anthropic", "sk-ant-selftest-second-9876").unwrap();
        assert_eq!(get(&service, "anthropic").as_deref(), Some("sk-ant-selftest-second-9876"), "update");
        assert_eq!(get(&service, "elevenlabs"), None, "other accounts unaffected");
        delete(&service, "anthropic").unwrap();
        assert_eq!(get(&service, "anthropic"), None);
        delete(&service, "anthropic").unwrap(); // already gone is fine
        assert!(save_key("selftest-provider", "   ").is_err(), "rejects empty key");
    }
}
