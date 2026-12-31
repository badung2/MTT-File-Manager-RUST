//! Per-exact-user serialization across even deliberately separate instances
//! and simultaneous interactive sessions. A low-integrity/user-owned mutex
//! with the same name must not become a privileged synchronization object.
use std::marker::PhantomData;
use std::rc::Rc;
use windows::core::{PCWSTR, PWSTR};
use windows::Win32::Foundation::{HANDLE, WAIT_ABANDONED, WAIT_OBJECT_0};
use windows::Win32::Security::Authorization::{
    ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
    GetSecurityInfo, SDDL_REVISION_1, SE_KERNEL_OBJECT,
};
use windows::Win32::Security::{
    ACCESS_ALLOWED_ACE, ACE_HEADER, ACL, DACL_SECURITY_INFORMATION, GetAce, IsValidSid,
    OWNER_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, PSID, SECURITY_ATTRIBUTES,
};
use windows::Win32::System::Threading::{CreateMutexW, ReleaseMutex, WaitForSingleObject};

use super::super::ipc_identity::{current_user_sid, LocalAllocation};
use super::super::owned_handle::OwnedHandle;

const SYSTEM_SID: &str = "S-1-5-18";
const ADMIN_SID: &str = "S-1-5-32-544";
const SDDL: &str = "O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)";
const LOCK_TIMEOUT_MILLIS: u32 = 20_000;

pub(super) struct PreferenceLock(OwnedHandle, PhantomData<Rc<()>>);

fn sid_text(sid: PSID) -> Result<String, String> {
    let mut text = PWSTR::null();
    unsafe {
        if !IsValidSid(sid).as_bool() {
            return Err("Invalid resident mutex security SID.".into());
        }
        ConvertSidToStringSidW(sid, &mut text).map_err(|error| error.to_string())?;
        let _allocation = LocalAllocation(text.0.cast());
        text.to_string().map_err(|error| error.to_string())
    }
}

fn assert_trusted_mutex(handle: HANDLE) -> Result<(), String> {
    let mut owner = PSID::default();
    let mut acl = std::ptr::null_mut::<ACL>();
    let mut descriptor = PSECURITY_DESCRIPTOR::default();
    let status = unsafe {
        GetSecurityInfo(
            handle,
            SE_KERNEL_OBJECT,
            OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
            Some(&mut owner),
            None,
            Some(&mut acl),
            None,
            Some(&mut descriptor),
        )
    };
    let _descriptor = LocalAllocation(descriptor.0);
    if status.is_err() || owner.0.is_null() || acl.is_null() {
        return Err("Could not verify resident mutex owner and ACL.".into());
    }
    let owner_sid = sid_text(owner)?;
    if owner_sid != ADMIN_SID && owner_sid != SYSTEM_SID {
        return Err("Untrusted resident mutex owner; no startup settings were changed.".into());
    }
    let mut system = false;
    let mut admins = false;
    // The newly created protected DACL has exactly two simple allow entries;
    // do not accept extra users/groups or unknown ACE types in an existing object.
    unsafe {
        if (*acl).AceCount != 2 {
            return Err("Untrusted resident mutex ACL; no startup settings were changed.".into());
        }
        for index in 0..2 {
            let mut ptr = std::ptr::null_mut();
            GetAce(acl, index, &mut ptr).map_err(|error| error.to_string())?;
            if ptr.is_null() {
                return Err("Missing resident mutex ACE.".into());
            }
            let header = &*ptr.cast::<ACE_HEADER>();
            if header.AceType != 0 || (header.AceSize as usize) < std::mem::size_of::<ACCESS_ALLOWED_ACE>() {
                return Err("Unexpected resident mutex ACE.".into());
            }
            let body = &*ptr.cast::<ACCESS_ALLOWED_ACE>();
            let identity = sid_text(PSID(std::ptr::from_ref(&body.SidStart).cast_mut().cast()))?;
            match identity.as_str() {
                SYSTEM_SID => system = true,
                ADMIN_SID => admins = true,
                _ => return Err("Untrusted access to the resident preference mutex.".into()),
            }
        }
    }
    if !system || !admins {
        return Err("Resident preference mutex is missing a trusted ACL entry.".into());
    }
    Ok(())
}

fn create_mutex(name: &str, sddl: &str) -> Result<OwnedHandle, String> {
    let name: Vec<_> = name.encode_utf16().chain(Some(0)).collect();
    let sddl: Vec<_> = sddl.encode_utf16().chain(Some(0)).collect();
    unsafe {
        let mut descriptor = PSECURITY_DESCRIPTOR::default();
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            PCWSTR(sddl.as_ptr()),
            SDDL_REVISION_1,
            &mut descriptor,
            None,
        ).map_err(|error| error.to_string())?;
        let _descriptor = LocalAllocation(descriptor.0);
        let attributes = SECURITY_ATTRIBUTES {
            nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor.0,
            bInheritHandle: false.into(),
        };
        let handle = CreateMutexW(Some(&attributes), false, PCWSTR(name.as_ptr()))
            .map_err(|error| error.to_string())?;
        OwnedHandle::new(handle).ok_or_else(|| "Could not open resident preference mutex.".into())
    }
}

impl PreferenceLock {
    pub(super) fn acquire() -> Result<Self, String> {
        let sid = current_user_sid().map_err(|error| format!("Cannot read current user SID ({error})."))?;
        let name = format!("Global\\BDExplorer.ResidentPreference.E3A9F1B2.{sid}");
        Self::acquire_named(&name, LOCK_TIMEOUT_MILLIS)
    }

    fn acquire_named(name: &str, timeout: u32) -> Result<Self, String> {
        let handle = create_mutex(name, SDDL)?;
        // CreateMutex ignores our descriptor if the name was already taken.
        // Inspect that real object before waiting on or using it.
        assert_trusted_mutex(handle.as_raw())?;
        match unsafe { WaitForSingleObject(handle.as_raw(), timeout) } {
            WAIT_OBJECT_0 | WAIT_ABANDONED => Ok(Self(handle, PhantomData)),
            _ => Err("Another BD Explorer instance is updating resident settings; try again.".into()),
        }
    }
}

impl Drop for PreferenceLock {
    fn drop(&mut self) {
        unsafe { let _ = ReleaseMutex(self.0.as_raw()); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unique_name() -> String {
        format!("Local\\BDExplorer.ResidentMutexProof.{}.{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos())
    }

    #[test]
    fn rejects_same_name_mutex_with_untrusted_acl() {
        if super::super::super::ipc_identity::require_elevated().is_err() { return; }
        let name = unique_name();
        let _fixture = create_mutex(&name, "O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GR;;;BU)").unwrap();
        assert!(PreferenceLock::acquire_named(&name, 5).is_err());
    }

    #[test]
    fn exact_user_lock_excludes_other_threads_and_releases() {
        if super::super::super::ipc_identity::require_elevated().is_err() { return; }
        let name = unique_name();
        let first = PreferenceLock::acquire_named(&name, 50).unwrap();
        let other = name.clone();
        assert!(std::thread::spawn(move || PreferenceLock::acquire_named(&other, 20).is_err())
            .join().unwrap());
        drop(first);
        assert!(PreferenceLock::acquire_named(&name, 50).is_ok());
    }
}
