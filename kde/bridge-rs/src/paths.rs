//! Paths and directory bootstrap, mirroring `runtime_dir()` in the Python
//! daemon.

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Paths {
    pub runtime_dir: PathBuf,
    pub socket: PathBuf,
    pub state: PathBuf,
    pub pid: PathBuf,
    pub script_dir: PathBuf,
    pub installed_script: PathBuf,
}

fn home_dir() -> PathBuf {
    PathBuf::from(env::var("HOME").unwrap_or_else(|_| "/".to_string()))
}

/// `$XDG_RUNTIME_DIR` (or `/run/user/<uid>`) + `end4-kde`, created 0700.
pub fn runtime_dir() -> PathBuf {
    let base = env::var("XDG_RUNTIME_DIR")
        .unwrap_or_else(|_| format!("/run/user/{}", unsafe { libc::getuid() }));
    let path = Path::new(&base).join("end4-kde");
    if let Err(err) = fs::create_dir_all(&path) {
        eprintln!("end4-kwin-bridge: cannot create {}: {err}", path.display());
        std::process::exit(1);
    }
    let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o700));
    path
}

pub fn installed_script_path() -> PathBuf {
    let data_home = env::var("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| home_dir().join(".local/share"));
    data_home.join("kwin/scripts/end4-pc-bridge/contents/code/main.js")
}

impl Paths {
    pub fn from_env() -> Self {
        let runtime_dir = runtime_dir();
        Self {
            socket: runtime_dir.join("bridge.sock"),
            state: runtime_dir.join("state.json"),
            pid: runtime_dir.join("daemon.pid"),
            script_dir: runtime_dir.join("scripts"),
            installed_script: installed_script_path(),
            runtime_dir,
        }
    }
}
