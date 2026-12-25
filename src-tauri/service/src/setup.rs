//! What the installer runs, as an administrator: `install`, `stop`, `remove`.

use std::ptr::{null, null_mut};
use std::thread;
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::{
    ERROR_FILE_NOT_FOUND, ERROR_SERVICE_ALREADY_RUNNING, ERROR_SERVICE_DOES_NOT_EXIST,
    ERROR_SERVICE_MARKED_FOR_DELETE, ERROR_SERVICE_NOT_ACTIVE,
};
use windows_sys::Win32::System::Services::{
    ChangeServiceConfig2W, ChangeServiceConfigW, CloseServiceHandle, ControlService,
    CreateServiceW, DeleteService, OpenSCManagerW, OpenServiceW, QueryServiceStatusEx,
    StartServiceW, SC_ACTION, SC_ACTION_RESTART, SC_HANDLE, SC_MANAGER_CONNECT,
    SC_MANAGER_CREATE_SERVICE, SC_STATUS_PROCESS_INFO, SERVICE_ALL_ACCESS, SERVICE_AUTO_START,
    SERVICE_CONFIG_DESCRIPTION, SERVICE_CONFIG_FAILURE_ACTIONS,
    SERVICE_CONFIG_FAILURE_ACTIONS_FLAG, SERVICE_CONFIG_REQUIRED_PRIVILEGES_INFO,
    SERVICE_CONTROL_STOP, SERVICE_DESCRIPTIONW, SERVICE_ERROR_NORMAL, SERVICE_FAILURE_ACTIONSW,
    SERVICE_FAILURE_ACTIONS_FLAG, SERVICE_QUERY_STATUS, SERVICE_REQUIRED_PRIVILEGES_INFOW,
    SERVICE_RUNNING, SERVICE_STATUS, SERVICE_STATUS_PROCESS, SERVICE_STOPPED,
    SERVICE_WIN32_OWN_PROCESS,
};
use windows_sys::Win32::UI::Shell::DeleteProfileW;

use crate::folder;
use crate::protocol::{ACCOUNT, ACCOUNT_SID, SERVICE};
use crate::win::{check, data_folder, install_folder, last_error, wide, Outcome};

const DESCRIPTION: &str =
    "Keeps OSNotepad's notes in a folder that only OSNotepad can open. OSNotepad does not start without it.";
/// How long the service may take to start or stop.
const PATIENCE: Duration = Duration::from_secs(30);

/// Makes the service or brings it up to date, closes the data folder, and starts
/// the service.
pub fn install() -> Outcome<()> {
    let manager = manager(SC_MANAGER_CONNECT | SC_MANAGER_CREATE_SERVICE)?;
    let service = create_or_update(&manager)?;
    configure(&service);
    // A running backend would have the files open.
    stop_service(&service)?;
    folder::close(&data_folder()?)?;
    start_service(&service)
}

/// Stops the service and with it every backend. Nothing to do if there is none.
pub fn stop() -> Outcome<()> {
    let manager = manager(SC_MANAGER_CONNECT)?;
    match open(&manager, SERVICE_ALL_ACCESS)? {
        Some(service) => stop_service(&service),
        None => Ok(()),
    }
}

/// Stops the service and removes it, with its account's own folder in C:\Users.
pub fn remove() -> Outcome<()> {
    let manager = manager(SC_MANAGER_CONNECT)?;
    if let Some(service) = open(&manager, SERVICE_ALL_ACCESS)? {
        stop_service(&service)?;
        // SAFETY: the handle is open.
        check(
            unsafe { DeleteService(service.0) },
            "cannot remove the service",
        )?;
    }
    delete_profile();
    Ok(())
}

/// Windows made this folder when the service first started, and can keep it open
/// for a moment after the service has stopped. There is nothing of OSNotepad in
/// it, so it is no problem if it stays.
fn delete_profile() {
    let sid = wide(ACCOUNT_SID);
    for _ in 0..10 {
        // SAFETY: the text ends in a zero; the other arguments may be null.
        let deleted = unsafe { DeleteProfileW(sid.as_ptr(), null(), null()) } != 0;
        if deleted || os_error() == ERROR_FILE_NOT_FOUND {
            return;
        }
        thread::sleep(Duration::from_millis(500));
    }
    eprintln!("osnotepad-service: the folder of the service's account was not deleted");
}

/// The process id of the running service, or `None` if it does not run. Any user
/// may ask this.
pub fn running_process() -> Outcome<Option<u32>> {
    let manager = manager(SC_MANAGER_CONNECT)?;
    let Some(service) = open(&manager, SERVICE_QUERY_STATUS)? else {
        return Ok(None);
    };
    let status = status(&service)?;
    Ok((status.dwProcessId != 0).then_some(status.dwProcessId))
}

struct Handle(SC_HANDLE);

impl Drop for Handle {
    fn drop(&mut self) {
        // SAFETY: open and ours alone.
        unsafe { CloseServiceHandle(self.0) };
    }
}

fn manager(rights: u32) -> Outcome<Handle> {
    // SAFETY: null means this computer's service list.
    let manager = unsafe { OpenSCManagerW(null(), null(), rights) };
    if manager.is_null() {
        return Err(last_error("cannot open Windows' list of services"));
    }
    Ok(Handle(manager))
}

fn open(manager: &Handle, rights: u32) -> Outcome<Option<Handle>> {
    // SAFETY: the name ends in a zero.
    let service = unsafe { OpenServiceW(manager.0, wide(SERVICE).as_ptr(), rights) };
    if !service.is_null() {
        return Ok(Some(Handle(service)));
    }
    if os_error() == ERROR_SERVICE_DOES_NOT_EXIST {
        return Ok(None);
    }
    Err(last_error("cannot open the service"))
}

fn os_error() -> u32 {
    std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32
}

fn create_or_update(manager: &Handle) -> Outcome<Handle> {
    let program = install_folder()?.join("osnotepad-service.exe");
    let command = wide(format!("\"{}\" run", program.display()));
    let (name, account) = (wide(SERVICE), wide(ACCOUNT));

    let deadline = Instant::now() + PATIENCE;
    loop {
        if let Some(service) = open(manager, SERVICE_ALL_ACCESS)? {
            // SAFETY: the texts end in zeros; null leaves a setting as it is.
            let ok = unsafe {
                ChangeServiceConfigW(
                    service.0,
                    SERVICE_WIN32_OWN_PROCESS,
                    SERVICE_AUTO_START,
                    SERVICE_ERROR_NORMAL,
                    command.as_ptr(),
                    null(),
                    null_mut(),
                    null(),
                    account.as_ptr(),
                    null(),
                    name.as_ptr(),
                )
            };
            if ok != 0 {
                return Ok(service);
            }
        } else {
            // SAFETY: as above. The account has no password.
            let service = unsafe {
                CreateServiceW(
                    manager.0,
                    name.as_ptr(),
                    name.as_ptr(),
                    SERVICE_ALL_ACCESS,
                    SERVICE_WIN32_OWN_PROCESS,
                    SERVICE_AUTO_START,
                    SERVICE_ERROR_NORMAL,
                    command.as_ptr(),
                    null(),
                    null_mut(),
                    null(),
                    account.as_ptr(),
                    null(),
                )
            };
            if !service.is_null() {
                return Ok(Handle(service));
            }
        }
        // It was removed a moment ago, and something still has it open.
        if os_error() != ERROR_SERVICE_MARKED_FOR_DELETE || Instant::now() > deadline {
            return Err(last_error("cannot set up the service"));
        }
        thread::sleep(Duration::from_millis(500));
    }
}

/// The settings the service also works without. A problem is only reported.
fn configure(service: &Handle) {
    let mut description = wide(DESCRIPTION);
    let description = SERVICE_DESCRIPTIONW {
        lpDescription: description.as_mut_ptr(),
    };
    set(service, SERVICE_CONFIG_DESCRIPTION, &description);

    // The service is no administrator, but Windows gives every service some
    // privileges. It keeps only the one every user has.
    let mut privileges = wide("SeChangeNotifyPrivilege\0");
    let privileges = SERVICE_REQUIRED_PRIVILEGES_INFOW {
        pmszRequiredPrivileges: privileges.as_mut_ptr(),
    };
    set(
        service,
        SERVICE_CONFIG_REQUIRED_PRIVILEGES_INFO,
        &privileges,
    );

    // If it fails, start it again after 5 seconds; count anew each day.
    let mut actions = [SC_ACTION {
        Type: SC_ACTION_RESTART,
        Delay: 5000,
    }; 3];
    let failure = SERVICE_FAILURE_ACTIONSW {
        dwResetPeriod: 24 * 60 * 60,
        lpRebootMsg: null_mut(),
        lpCommand: null_mut(),
        cActions: actions.len() as u32,
        lpsaActions: actions.as_mut_ptr(),
    };
    set(service, SERVICE_CONFIG_FAILURE_ACTIONS, &failure);
    let also_errors = SERVICE_FAILURE_ACTIONS_FLAG {
        fFailureActionsOnNonCrashFailures: 1,
    };
    set(service, SERVICE_CONFIG_FAILURE_ACTIONS_FLAG, &also_errors);
}

fn set<T>(service: &Handle, setting: u32, value: &T) {
    // SAFETY: `value` is the structure that belongs to `setting`, and what it
    // points to lives until the call returns.
    let ok = unsafe { ChangeServiceConfig2W(service.0, setting, (&raw const *value).cast()) };
    if let Err(e) = check(ok, "a setting of the service was not changed") {
        eprintln!("osnotepad-service: {e} (setting {setting})");
    }
}

fn status(service: &Handle) -> Outcome<SERVICE_STATUS_PROCESS> {
    // SAFETY: plain data that Windows fills in, of the size given.
    unsafe {
        let mut status: SERVICE_STATUS_PROCESS = std::mem::zeroed();
        let mut size = 0;
        let ok = QueryServiceStatusEx(
            service.0,
            SC_STATUS_PROCESS_INFO,
            (&raw mut status).cast(),
            size_of_val(&status) as u32,
            &mut size,
        );
        check(ok, "cannot see if the service runs")?;
        Ok(status)
    }
}

fn wait_for(service: &Handle, wanted: u32, or_stopped: bool) -> Outcome<()> {
    let deadline = Instant::now() + PATIENCE;
    loop {
        let now = status(service)?;
        if now.dwCurrentState == wanted {
            return Ok(());
        }
        if or_stopped && now.dwCurrentState == SERVICE_STOPPED {
            return Err(format!(
                "the service stopped again (code {} {})",
                now.dwWin32ExitCode, now.dwServiceSpecificExitCode
            ));
        }
        if Instant::now() > deadline {
            return Err("the service takes too long".into());
        }
        thread::sleep(Duration::from_millis(100));
    }
}

fn start_service(service: &Handle) -> Outcome<()> {
    // SAFETY: no arguments are given.
    if unsafe { StartServiceW(service.0, 0, null()) } == 0
        && os_error() != ERROR_SERVICE_ALREADY_RUNNING
    {
        return Err(last_error("cannot start the service"));
    }
    wait_for(service, SERVICE_RUNNING, true)
}

/// Waits until the program itself has ended, not only until Windows calls the
/// service stopped: its file must be free for an update.
fn stop_service(service: &Handle) -> Outcome<()> {
    let process = status(service)?.dwProcessId;
    // SAFETY: plain data that Windows fills in.
    let ok = unsafe {
        let mut status: SERVICE_STATUS = std::mem::zeroed();
        ControlService(service.0, SERVICE_CONTROL_STOP, &mut status)
    };
    if ok == 0 {
        if os_error() == ERROR_SERVICE_NOT_ACTIVE {
            return Ok(());
        }
        return Err(last_error("cannot stop the service"));
    }
    wait_for(service, SERVICE_STOPPED, false)?;
    wait_for_exit(process);
    Ok(())
}

fn wait_for_exit(process: u32) {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::SYNCHRONIZE;
    use windows_sys::Win32::System::Threading::OpenProcess;

    // SAFETY: plain call; the handle is checked and owned.
    let handle = unsafe { OpenProcess(SYNCHRONIZE, 0, process) };
    if let Ok(handle) = crate::win::owned(handle, "") {
        let _ = crate::win::wait(&[handle.as_raw_handle()], Some(PATIENCE));
    }
}
