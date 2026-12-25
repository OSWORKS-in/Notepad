//! The service as Windows runs it.

use std::os::windows::io::{AsRawHandle, OwnedHandle};
use std::ptr::null_mut;
use std::sync::{Arc, OnceLock};

use windows_sys::core::PWSTR;
use windows_sys::Win32::Foundation::{
    ERROR_CALL_NOT_IMPLEMENTED, ERROR_SERVICE_SPECIFIC_ERROR, NO_ERROR,
};
use windows_sys::Win32::System::Services::{
    RegisterServiceCtrlHandlerExW, SetServiceStatus, StartServiceCtrlDispatcherW,
    SERVICE_ACCEPT_SHUTDOWN, SERVICE_ACCEPT_STOP, SERVICE_CONTROL_INTERROGATE,
    SERVICE_CONTROL_SHUTDOWN, SERVICE_CONTROL_STOP, SERVICE_RUNNING, SERVICE_START_PENDING,
    SERVICE_STATUS, SERVICE_STATUS_HANDLE, SERVICE_STOPPED, SERVICE_STOP_PENDING,
    SERVICE_TABLE_ENTRYW, SERVICE_WIN32_OWN_PROCESS,
};
use windows_sys::Win32::System::Threading::SetEvent;

use crate::backend::delete_leftovers;
use crate::protocol::SERVICE;
use crate::server::{log, Server};
use crate::win::{check, data_folder, install_folder, last_error, new_event, wide, Outcome};

/// Set when Windows asks the service to stop.
static STOP: OnceLock<Arc<OwnedHandle>> = OnceLock::new();
/// Where the state of the service is reported (a SERVICE_STATUS_HANDLE).
static STATUS: OnceLock<usize> = OnceLock::new();

/// Hands this program over to Windows' service control. Returns when the service
/// has stopped.
pub fn run() -> Outcome<()> {
    let mut name = wide(SERVICE);
    let table = [
        SERVICE_TABLE_ENTRYW {
            lpServiceName: name.as_mut_ptr(),
            lpServiceProc: Some(service_main),
        },
        SERVICE_TABLE_ENTRYW {
            lpServiceName: null_mut(),
            lpServiceProc: None,
        },
    ];
    // SAFETY: the table and the name live until the call returns.
    check(
        unsafe { StartServiceCtrlDispatcherW(table.as_ptr()) },
        "only Windows can run this as a service",
    )
}

extern "system" fn service_main(_count: u32, _arguments: *mut PWSTR) {
    let stop = match new_event() {
        Ok(event) => Arc::new(event),
        Err(_) => return,
    };
    let _ = STOP.set(stop.clone());

    // SAFETY: the name ends in a zero, and `control` is a function of this program.
    let status =
        unsafe { RegisterServiceCtrlHandlerExW(wide(SERVICE).as_ptr(), Some(control), null_mut()) };
    if status.is_null() {
        return;
    }
    let _ = STATUS.set(status as usize);
    report(SERVICE_START_PENDING, false);

    let result = serve(stop);
    if let (Err(e), Ok(data)) = (&result, data_folder()) {
        log(&data, e);
    }
    report(SERVICE_STOPPED, result.is_err());
}

fn serve(stop: Arc<OwnedHandle>) -> Outcome<()> {
    let data = data_folder()?;
    delete_leftovers(&data);
    let release = install_folder()?.join("rel");
    let server = Arc::new(Server::new(release, data, stop)?);
    let pipe = server.open()?;
    report(SERVICE_RUNNING, false);
    server.serve(pipe)
}

extern "system" fn control(
    control: u32,
    _event: u32,
    _data: *mut core::ffi::c_void,
    _context: *mut core::ffi::c_void,
) -> u32 {
    match control {
        SERVICE_CONTROL_STOP | SERVICE_CONTROL_SHUTDOWN => {
            report(SERVICE_STOP_PENDING, false);
            if let Some(stop) = STOP.get() {
                // SAFETY: the event is open for as long as the program runs.
                unsafe { SetEvent(stop.as_raw_handle()) };
            }
            NO_ERROR
        }
        SERVICE_CONTROL_INTERROGATE => NO_ERROR,
        _ => ERROR_CALL_NOT_IMPLEMENTED,
    }
}

/// Tells Windows what the service is doing.
fn report(state: u32, failed: bool) {
    let Some(&handle) = STATUS.get() else { return };
    let busy = matches!(state, SERVICE_START_PENDING | SERVICE_STOP_PENDING);
    let status = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: state,
        dwControlsAccepted: if state == SERVICE_RUNNING {
            SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN
        } else {
            0
        },
        dwWin32ExitCode: if failed {
            ERROR_SERVICE_SPECIFIC_ERROR
        } else {
            NO_ERROR
        },
        dwServiceSpecificExitCode: u32::from(failed),
        dwCheckPoint: 0,
        // Ending the backends can take some seconds.
        dwWaitHint: if busy { 20_000 } else { 0 },
    };
    // SAFETY: the handle is from RegisterServiceCtrlHandlerExW and never closed.
    if unsafe { SetServiceStatus(handle as SERVICE_STATUS_HANDLE, &status) } == 0 {
        eprintln!("osnotepad-service: {}", last_error("cannot report"));
    }
}
