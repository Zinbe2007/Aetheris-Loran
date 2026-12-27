//! Pure Rust PTY session management using libc::openpty/fork/exec.
//! Spawns the current non-root user's login shell and guarantees reliable
//! SIGHUP -> SIGTERM -> SIGKILL process-group cleanup with waitpid reaping
//! so zero zombie or orphan child processes remain.

use std::ffi::CString;
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::io::RawFd;
use std::path::PathBuf;
use std::time::{Duration, Instant};

#[derive(Debug, Clone)]
pub struct PtyConfig {
    pub cols: u16,
    pub rows: u16,
    pub shell: Option<String>,
    pub cwd: Option<String>,
}

impl Default for PtyConfig {
    fn default() -> Self {
        Self {
            cols: 96,
            rows: 28,
            shell: None,
            cwd: None,
        }
    }
}

pub struct PtySession {
    master_fd: RawFd,
    child_pid: libc::pid_t,
    cols: u16,
    rows: u16,
    closed: bool,
}

fn resolve_default_shell() -> String {
    if let Ok(sh) = std::env::var("SHELL")
        && !sh.trim().is_empty()
        && PathBuf::from(&sh).is_file()
    {
        return sh;
    }
    for candidate in ["/bin/bash", "/usr/bin/bash", "/bin/sh", "/usr/bin/sh"] {
        if PathBuf::from(candidate).is_file() {
            return candidate.to_string();
        }
    }
    "/bin/sh".to_string()
}

fn resolve_home_dir() -> String {
    if let Ok(home) = std::env::var("HOME")
        && !home.trim().is_empty()
        && PathBuf::from(&home).is_dir()
    {
        return home;
    }
    "/tmp".to_string()
}

impl PtySession {
    #[allow(unsafe_code)]
    pub fn spawn(cfg: &PtyConfig) -> io::Result<Self> {
        let cols = cfg.cols.max(10);
        let rows = cfg.rows.max(4);
        let shell_path = cfg
            .shell
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .map(ToOwned::to_owned)
            .unwrap_or_else(resolve_default_shell);
        let cwd_path = cfg
            .cwd
            .as_deref()
            .filter(|s| !s.trim().is_empty() && PathBuf::from(s).is_dir())
            .map(ToOwned::to_owned)
            .unwrap_or_else(resolve_home_dir);

        let shell_c = CString::new(shell_path.as_bytes())
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid shell path"))?;
        let argv0_str = format!(
            "-{}",
            PathBuf::from(&shell_path)
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "bash".to_string())
        );
        let argv0_c = CString::new(argv0_str.as_bytes())
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid argv0"))?;
        let cwd_c = CString::new(PathBuf::from(&cwd_path).as_os_str().as_bytes())
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid cwd"))?;

        let ws = libc::winsize {
            ws_row: rows,
            ws_col: cols,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };

        let mut master: libc::c_int = -1;
        let mut slave: libc::c_int = -1;
        let rc = unsafe {
            libc::openpty(
                &mut master,
                &mut slave,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &ws,
            )
        };
        if rc != 0 {
            return Err(io::Error::last_os_error());
        }

        // Prevent master FD from leaking into unrelated exec'd processes.
        unsafe {
            libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC);
            let flags = libc::fcntl(master, libc::F_GETFL, 0);
            if flags >= 0 {
                libc::fcntl(master, libc::F_SETFL, flags | libc::O_NONBLOCK);
            }
        }

        let pid = unsafe { libc::fork() };
        if pid < 0 {
            let err = io::Error::last_os_error();
            unsafe {
                libc::close(master);
                libc::close(slave);
            }
            return Err(err);
        }

        if pid == 0 {
            // Child process: create a new session & controlling terminal.
            unsafe {
                libc::close(master);
                libc::setsid();
                libc::ioctl(slave, libc::TIOCSCTTY as _, 0);
                libc::dup2(slave, libc::STDIN_FILENO);
                libc::dup2(slave, libc::STDOUT_FILENO);
                libc::dup2(slave, libc::STDERR_FILENO);
                if slave > 2 {
                    libc::close(slave);
                }
                libc::chdir(cwd_c.as_ptr());

                // Reset signals so the interactive shell behaves normally.
                libc::signal(libc::SIGHUP, libc::SIG_DFL);
                libc::signal(libc::SIGINT, libc::SIG_DFL);
                libc::signal(libc::SIGQUIT, libc::SIG_DFL);
                libc::signal(libc::SIGTERM, libc::SIG_DFL);
                libc::signal(libc::SIGPIPE, libc::SIG_DFL);

                let set_env = |k: &str, v: &str| {
                    if let (Ok(kc), Ok(vc)) = (CString::new(k), CString::new(v)) {
                        libc::setenv(kc.as_ptr(), vc.as_ptr(), 1);
                    }
                };
                set_env("TERM", "xterm-256color");
                set_env("COLORTERM", "truecolor");
                set_env("SHELL", &shell_path);
                set_env("HOME", &cwd_path);

                let argv = [argv0_c.as_ptr(), std::ptr::null()];
                libc::execv(shell_c.as_ptr(), argv.as_ptr());
                libc::_exit(127);
            }
        }

        // Parent closes slave end immediately so EOF/SIGHUP work cleanly.
        unsafe {
            libc::close(slave);
        }

        Ok(Self {
            master_fd: master,
            child_pid: pid,
            cols,
            rows,
            closed: false,
        })
    }

    pub fn master_fd(&self) -> RawFd {
        self.master_fd
    }

    pub fn child_pid(&self) -> libc::pid_t {
        self.child_pid
    }

    pub fn size(&self) -> (u16, u16) {
        (self.cols, self.rows)
    }

    #[allow(unsafe_code)]
    pub fn write_all(&self, data: &[u8]) -> io::Result<()> {
        if self.closed || self.master_fd < 0 {
            return Err(io::Error::new(io::ErrorKind::BrokenPipe, "pty closed"));
        }
        let mut written = 0usize;
        let deadline = Instant::now() + Duration::from_secs(2);
        while written < data.len() {
            let n = unsafe {
                libc::write(
                    self.master_fd,
                    data[written..].as_ptr() as *const libc::c_void,
                    data.len() - written,
                )
            };
            if n > 0 {
                written += n as usize;
                continue;
            }
            if n < 0 {
                let err = io::Error::last_os_error();
                if err.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                if err.kind() == io::ErrorKind::WouldBlock && Instant::now() < deadline {
                    std::thread::sleep(Duration::from_millis(5));
                    continue;
                }
                return Err(err);
            }
        }
        Ok(())
    }

    #[allow(unsafe_code)]
    pub fn read_nonblocking(&self, buf: &mut [u8]) -> io::Result<Option<usize>> {
        if self.closed || self.master_fd < 0 {
            return Ok(None);
        }
        let n = unsafe { libc::read(self.master_fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len()) };
        if n > 0 {
            Ok(Some(n as usize))
        } else if n == 0 {
            Ok(None)
        } else {
            let err = io::Error::last_os_error();
            if err.kind() == io::ErrorKind::WouldBlock || err.kind() == io::ErrorKind::Interrupted {
                Ok(Some(0))
            } else if err.raw_os_error() == Some(libc::EIO) {
                // Linux PTY returns EIO when slave side has closed.
                Ok(None)
            } else {
                Err(err)
            }
        }
    }

    #[allow(unsafe_code)]
    pub fn resize(&mut self, cols: u16, rows: u16) -> io::Result<()> {
        let cols = cols.max(10);
        let rows = rows.max(4);
        self.cols = cols;
        self.rows = rows;
        if self.closed || self.master_fd < 0 {
            return Ok(());
        }
        let ws = libc::winsize {
            ws_row: rows,
            ws_col: cols,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };
        let rc = unsafe { libc::ioctl(self.master_fd, libc::TIOCSWINSZ as _, &ws) };
        if rc != 0 {
            Err(io::Error::last_os_error())
        } else {
            Ok(())
        }
    }

    #[allow(unsafe_code)]
    pub fn send_signal(&self, sig: libc::c_int) -> io::Result<()> {
        if self.closed || self.child_pid <= 0 {
            return Ok(());
        }
        // Negative PID targets the entire foreground process group.
        let rc = unsafe { libc::kill(-self.child_pid, sig) };
        if rc == 0 {
            Ok(())
        } else {
            let err = io::Error::last_os_error();
            if err.raw_os_error() == Some(libc::ESRCH) {
                Ok(())
            } else {
                // Fallback to direct child PID if group lookup failed.
                let rc2 = unsafe { libc::kill(self.child_pid, sig) };
                if rc2 == 0 || io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH) {
                    Ok(())
                } else {
                    Err(err)
                }
            }
        }
    }

    #[allow(unsafe_code)]
    pub fn try_reap(&mut self) -> Option<i32> {
        if self.child_pid <= 0 {
            return None;
        }
        let mut status: libc::c_int = 0;
        let rc = unsafe { libc::waitpid(self.child_pid, &mut status, libc::WNOHANG) };
        if rc == self.child_pid {
            self.child_pid = -1;
            let code = if libc::WIFEXITED(status) {
                libc::WEXITSTATUS(status)
            } else if libc::WIFSIGNALED(status) {
                128 + libc::WTERMSIG(status)
            } else {
                -1
            };
            Some(code)
        } else {
            None
        }
    }

    /// Reliably terminates the PTY child process group (SIGHUP -> SIGTERM -> SIGKILL)
    /// and reaps the child so no zombie/orphan remains.
    #[allow(unsafe_code)]
    pub fn shutdown(&mut self) {
        if self.closed {
            return;
        }
        self.closed = true;

        if self.master_fd >= 0 {
            unsafe {
                libc::close(self.master_fd);
            }
            self.master_fd = -1;
        }

        if self.child_pid <= 0 {
            return;
        }

        if self.try_reap().is_some() {
            return;
        }

        for (sig, wait_ms) in [
            (libc::SIGHUP, 150u64),
            (libc::SIGTERM, 200u64),
            (libc::SIGKILL, 300u64),
        ] {
            let _ = self.send_signal(sig);
            let deadline = Instant::now() + Duration::from_millis(wait_ms);
            while Instant::now() < deadline {
                if self.try_reap().is_some() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(15));
            }
        }
        // Final blocking wait only after SIGKILL.
        let mut status: libc::c_int = 0;
        let _ = unsafe { libc::waitpid(self.child_pid, &mut status, 0) };
        self.child_pid = -1;
    }
}

impl Drop for PtySession {
    fn drop(&mut self) {
        self.shutdown();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn spawns_runs_command_and_reaps_cleanly() {
        let mut pty = PtySession::spawn(&PtyConfig {
            cols: 80,
            rows: 24,
            shell: Some("/bin/sh".to_string()),
            cwd: Some("/tmp".to_string()),
        })
        .expect("spawn pty");

        pty.write_all(b"echo AETHERIS_PTY_OK\nexit 0\n")
            .expect("write command");

        let mut collected = Vec::new();
        let mut buf = [0u8; 4096];
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            match pty.read_nonblocking(&mut buf) {
                Ok(Some(n)) if n > 0 => collected.extend_from_slice(&buf[..n]),
                Ok(None) => break,
                _ => std::thread::sleep(Duration::from_millis(20)),
            }
        }
        let text = String::from_utf8_lossy(&collected);
        assert!(text.contains("AETHERIS_PTY_OK"), "unexpected output: {text}");
        let pid = pty.child_pid();
        pty.shutdown();
        if pid > 0 {
            let mut status: libc::c_int = 0;
            #[allow(unsafe_code)]
            let rc = unsafe { libc::waitpid(pid, &mut status, libc::WNOHANG) };
            assert!(rc <= 0, "child should already be reaped");
        }
    }
}
