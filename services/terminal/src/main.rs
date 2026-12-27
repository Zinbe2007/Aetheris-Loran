//! Pure Rust terminal daemon speaking newline-delimited JSON on stdin/stdout.
//! Zero Qt/QML/qrc coupling. Automatically shuts down and reaps the PTY child
//! process group when stdin closes or `shutdown` is received.

use aetheris_terminal::pty::{PtyConfig, PtySession};
use aetheris_terminal::vt::{TerminalBuffer, TerminalSnapshot};
use serde::{Deserialize, Serialize};
use std::io::{self, BufRead, BufReader, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Debug, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
enum Command {
    Spawn {
        cols: Option<u16>,
        rows: Option<u16>,
        shell: Option<String>,
        cwd: Option<String>,
    },
    Write {
        data: String,
    },
    Resize {
        cols: u16,
        rows: u16,
    },
    Scroll {
        delta: isize,
    },
    ScrollBottom,
    Signal {
        name: String,
    },
    Snapshot,
    Close,
    Shutdown,
}

#[derive(Debug, Serialize)]
#[serde(tag = "event", rename_all = "snake_case")]
enum Event<'a> {
    Ready {
        pid: i32,
        cols: u16,
        rows: u16,
        user: &'a str,
    },
    Snapshot {
        #[serde(flatten)]
        snapshot: TerminalSnapshot,
    },
    Exited {
        code: i32,
    },
    Error {
        message: &'a str,
    },
}

fn emit(out: &Arc<Mutex<io::Stdout>>, event: &Event<'_>) {
    if let Ok(line) = serde_json::to_string(event)
        && let Ok(mut guard) = out.lock()
    {
        let _ = guard.write_all(line.as_bytes());
        let _ = guard.write_all(b"\n");
        let _ = guard.flush();
    }
}

#[allow(unsafe_code)]
fn poll_pty_readable(fd: libc::c_int, timeout_ms: i32) -> bool {
    let mut pfd = libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    };
    let rc = unsafe { libc::poll(&mut pfd, 1, timeout_ms) };
    rc > 0 && (pfd.revents & (libc::POLLIN | libc::POLLHUP | libc::POLLERR)) != 0
}

fn parse_signal(name: &str) -> Option<libc::c_int> {
    match name.to_ascii_uppercase().as_str() {
        "SIGINT" | "INT" => Some(libc::SIGINT),
        "SIGTERM" | "TERM" => Some(libc::SIGTERM),
        "SIGHUP" | "HUP" => Some(libc::SIGHUP),
        "SIGKILL" | "KILL" => Some(libc::SIGKILL),
        _ => None,
    }
}

fn current_user_name() -> String {
    std::env::var("USER")
        .or_else(|_| std::env::var("LOGNAME"))
        .unwrap_or_else(|_| "user".to_string())
}

fn main() {
    let out = Arc::new(Mutex::new(io::stdout()));
    let stop = Arc::new(AtomicBool::new(false));
    let (tx, rx) = mpsc::channel::<Command>();

    let stop_reader = Arc::clone(&stop);
    thread::spawn(move || {
        let stdin = io::stdin();
        let reader = BufReader::new(stdin.lock());
        for line in reader.lines() {
            let Ok(text) = line else { break };
            let trimmed = text.trim();
            if trimmed.is_empty() {
                continue;
            }
            if let Ok(cmd) = serde_json::from_str::<Command>(trimmed) {
                let is_shutdown = matches!(cmd, Command::Shutdown);
                let _ = tx.send(cmd);
                if is_shutdown {
                    break;
                }
            }
        }
        stop_reader.store(true, Ordering::SeqCst);
    });

    let user = current_user_name();
    let mut pty: Option<PtySession> = None;
    let mut vt = TerminalBuffer::new(96, 28);
    let mut dirty = false;
    let mut last_emit = Instant::now() - Duration::from_secs(1);
    let mut read_buf = [0u8; 16384];

    while !stop.load(Ordering::SeqCst) {
        // Drain pending commands first for snappy UI responsiveness.
        while let Ok(cmd) = rx.try_recv() {
            match cmd {
                Command::Spawn {
                    cols,
                    rows,
                    shell,
                    cwd,
                } => {
                    if let Some(mut old) = pty.take() {
                        old.shutdown();
                    }
                    let cfg = PtyConfig {
                        cols: cols.unwrap_or(96).max(10),
                        rows: rows.unwrap_or(28).max(4),
                        shell,
                        cwd,
                    };
                    vt = TerminalBuffer::new(cfg.cols as usize, cfg.rows as usize);
                    match PtySession::spawn(&cfg) {
                        Ok(session) => {
                            let pid = session.child_pid();
                            let (c, r) = session.size();
                            pty = Some(session);
                            emit(
                                &out,
                                &Event::Ready {
                                    pid,
                                    cols: c,
                                    rows: r,
                                    user: &user,
                                },
                            );
                            dirty = true;
                        }
                        Err(err) => {
                            let msg = format!("启动终端会话失败：{err}");
                            emit(&out, &Event::Error { message: &msg });
                        }
                    }
                }
                Command::Write { data } => {
                    if let Some(ref session) = pty {
                        vt.scroll_to_bottom();
                        if let Err(err) = session.write_all(data.as_bytes()) {
                            let msg = format!("写入终端失败：{err}");
                            emit(&out, &Event::Error { message: &msg });
                        }
                        dirty = true;
                    }
                }
                Command::Resize { cols, rows } => {
                    let c = cols.max(10);
                    let r = rows.max(4);
                    vt.resize(c as usize, r as usize);
                    if let Some(ref mut session) = pty {
                        let _ = session.resize(c, r);
                    }
                    dirty = true;
                }
                Command::Scroll { delta } => {
                    vt.scroll_by(delta);
                    dirty = true;
                    last_emit = Instant::now() - Duration::from_secs(1);
                }
                Command::ScrollBottom => {
                    vt.scroll_to_bottom();
                    dirty = true;
                    last_emit = Instant::now() - Duration::from_secs(1);
                }
                Command::Signal { name } => {
                    if let (Some(session), Some(sig)) = (pty.as_ref(), parse_signal(&name)) {
                        let _ = session.send_signal(sig);
                    }
                }
                Command::Snapshot => {
                    emit(
                        &out,
                        &Event::Snapshot {
                            snapshot: vt.snapshot(),
                        },
                    );
                    dirty = false;
                    last_emit = Instant::now();
                }
                Command::Close => {
                    if let Some(mut session) = pty.take() {
                        session.shutdown();
                        emit(&out, &Event::Exited { code: 0 });
                    }
                }
                Command::Shutdown => {
                    stop.store(true, Ordering::SeqCst);
                    break;
                }
            }
        }

        if stop.load(Ordering::SeqCst) {
            break;
        }

        // Poll PTY output if active.
        let mut exited_code: Option<i32> = None;
        if let Some(ref mut session) = pty {
            if poll_pty_readable(session.master_fd(), 25) {
                let mut total = 0usize;
                loop {
                    match session.read_nonblocking(&mut read_buf) {
                        Ok(Some(0)) => break,
                        Ok(Some(n)) => {
                            vt.feed_bytes(&read_buf[..n]);
                            total += n;
                            if total >= 65536 {
                                break;
                            }
                        }
                        Ok(None) => {
                            exited_code = Some(session.try_reap().unwrap_or(0));
                            break;
                        }
                        Err(_) => {
                            exited_code = Some(session.try_reap().unwrap_or(-1));
                            break;
                        }
                    }
                }
                if total > 0 {
                    dirty = true;
                }
            } else if let Some(code) = session.try_reap() {
                exited_code = Some(code);
            }
        } else {
            thread::sleep(Duration::from_millis(25));
        }

        if dirty && last_emit.elapsed() >= Duration::from_millis(24) {
            emit(
                &out,
                &Event::Snapshot {
                    snapshot: vt.snapshot(),
                },
            );
            dirty = false;
            last_emit = Instant::now();
        }

        if let Some(code) = exited_code {
            if let Some(mut session) = pty.take() {
                session.shutdown();
            }
            emit(
                &out,
                &Event::Snapshot {
                    snapshot: vt.snapshot(),
                },
            );
            emit(&out, &Event::Exited { code });
            dirty = false;
        }
    }

    if let Some(mut session) = pty.take() {
        session.shutdown();
    }
}
