// A per-request SSH executable and detached job supervisor.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::os::fd::OwnedFd;
use std::{
    env,
    fs::{self, File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::AsRawFd,
        net::UnixStream,
        process::CommandExt,
    },
    path::{Path, PathBuf},
    process::{Command, Stdio},
    thread,
    time::Duration,
};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
const FRAME: usize = 1024 * 1024;
const FILE_LIMIT: u64 = 8 * 1024 * 1024;
const CHUNK: usize = 24576;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Hello,
    Hash {
        root: String,
        path: String,
    },
    Start {
        id: String,
        root: String,
        sources: Vec<(String, String)>,
        command: String,
        artifacts: Vec<String>,
    },
    Read {
        id: String,
        offset: u64,
    },
    Cancel {
        id: String,
    },
    Artifact {
        id: String,
        path: String,
        offset: u64,
    },
}

fn valid(path: &str) -> bool {
    !path.is_empty()
        && path.len() < 4096
        && path.split('/').all(|p| {
            !p.is_empty()
                && p != "."
                && p != ".."
                && !p.contains('\\')
                && !p.chars().any(char::is_control)
        })
}

// Walk from an anchored descriptor without following symlinks, including in the root.
fn open_file(root: &str, path: &str) -> Result<File> {
    if !valid(path) || !root.starts_with('/') || !valid(&root[1..]) {
        return Err("invalid path".into());
    }
    let mut fd = File::open("/")?;
    let full = format!("{}/{}", &root[1..], path);
    let mut parts = full.split('/').peekable();
    while let Some(part) = parts.next() {
        let directory = if parts.peek().is_some() {
            libc::O_DIRECTORY
        } else {
            0
        };
        fd = OpenOptions::new()
            .read(true)
            .custom_flags(directory | libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(format!("/proc/self/fd/{}/{}", fd.as_raw_fd(), part))?;
    }
    let m = fd.metadata()?;
    if !m.is_file() || m.nlink() != 1 || m.len() > FILE_LIMIT {
        return Err("unsupported file".into());
    }
    Ok(fd)
}
fn content(root: &str, path: &str) -> Result<(Vec<u8>, u32)> {
    let f = open_file(root, path)?;
    let mode = f.metadata()?.mode();
    let mut data = Vec::new();
    f.take(FILE_LIMIT + 1).read_to_end(&mut data)?;
    if data.len() as u64 > FILE_LIMIT {
        return Err("file too large".into());
    }
    Ok((data, mode))
}
fn state() -> Result<PathBuf> {
    let home = env::var("HOME")?;
    let dir = Path::new(&home).join(".kipd0-jobs-v1");
    fs::create_dir_all(&dir)?;
    let m = fs::symlink_metadata(&dir)?;
    if !m.is_dir() || m.mode() & 0o077 != 0 || m.uid() != unsafe { libc::geteuid() } {
        return Err("unsafe job store".into());
    }
    Ok(dir)
}
fn job(id: &str) -> Result<PathBuf> {
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("invalid job id".into());
    }
    Ok(state()?.join(id))
}
fn locked(f: &File) -> bool {
    unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) == 0 }
}
fn begin(
    id: String,
    root: String,
    sources: Vec<(String, String)>,
    command: String,
    artifacts: Vec<String>,
) -> Result<Value> {
    if sources.len() > 10000
        || command.is_empty()
        || command.len() > 32768
        || artifacts.len() > 64
        || !artifacts.iter().all(|p| valid(p))
    {
        return Err("invalid job specification".into());
    }
    let base = state()?;
    let admission = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(base.join("admission"))?;
    if !locked(&admission) {
        return Err("busy".into());
    }
    let entries = fs::read_dir(&base)?.collect::<io::Result<Vec<_>>>()?;
    if entries.len() > 32 {
        return Err("job history full".into());
    }
    let active = entries
        .iter()
        .filter_map(|e| File::open(e.path().join("lease")).ok())
        .filter(|f| !locked(f))
        .count();
    if active >= 2 {
        return Err("job limit".into());
    }
    let dir = job(&id)?;
    fs::create_dir(&dir)?;
    let setup = (|| -> Result<()> {
        let tree = dir.join("source");
        fs::create_dir(&tree)?;
        let mut total = 0;
        for (path, expected) in sources {
            let (data, mode) = content(&root, &path)?;
            total += data.len();
            if total > 128 * 1024 * 1024 || format!("{:x}", Sha256::digest(&data)) != expected {
                return Err("snapshot verification failed".into());
            }
            let dest = tree.join(path);
            fs::create_dir_all(dest.parent().ok_or("missing parent")?)?;
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600 | (mode & 0o100))
                .open(dest)?;
            file.write_all(&data)?;
        }
        fs::write(dir.join("artifacts"), serde_json::to_vec(&artifacts)?)?;
        fs::write(dir.join("command"), command)?;
        File::create(dir.join("log"))?;
        let lease = File::create(dir.join("lease"))?;
        if !locked(&lease) {
            return Err("job lease".into());
        }
        let fd = lease.as_raw_fd();
        let mut proc = Command::new(env::current_exe()?);
        proc.arg("worker")
            .arg(id)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        // Inherit the locked open file description across exec. The worker retains it until exit.
        unsafe {
            proc.pre_exec(move || {
                if libc::setsid() < 0 || libc::fcntl(fd, libc::F_SETFD, 0) < 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        proc.env("KIPD0_LEASE_FD", fd.to_string()).spawn()?;
        Ok(())
    })();
    if let Err(error) = setup {
        fs::remove_dir_all(&dir)?;
        return Err(error);
    }
    Ok(json!({"state":"running"}))
}
fn worker(dir: &Path) -> Result<()> {
    let fd = env::var("KIPD0_LEASE_FD")?.parse::<i32>()?;
    if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err("missing lease".into());
    }
    let command = fs::read_to_string(dir.join("command"))?;
    fs::remove_file(dir.join("command"))?;
    let (mut reader, writer) = UnixStream::pair()?;
    reader.set_nonblocking(true)?;
    let mut child = Command::new("sh")
        .arg("-c")
        .arg(command)
        .current_dir(dir.join("source"))
        .env_remove("KIPD0_LEASE_FD")
        .process_group(0)
        .stdin(Stdio::null())
        .stdout(Stdio::from(OwnedFd::from(writer.try_clone()?)))
        .stderr(Stdio::from(OwnedFd::from(writer)))
        .spawn()?;
    let mut log = OpenOptions::new().append(true).open(dir.join("log"))?;
    let mut stored = 0;
    let mut truncated = false;
    let mut cancelled = false;
    let mut last_status = None;
    loop {
        let mut buf = [0u8; 16384];
        let count = match reader.read(&mut buf) {
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => 0,
            Err(e) => return Err(e.into()),
        };
        let keep = count.min(FILE_LIMIT as usize - stored);
        log.write_all(&buf[..keep])?;
        stored += keep;
        truncated |= keep < count;
        if let Some(status) = last_status {
            if count == 0 {
                return finish(
                    dir,
                    json!({"state":if cancelled{"cancelled"}else{"finished"},"exit":status,"truncated":truncated}),
                );
            }
        } else {
            if dir.join("cancel").exists() && !cancelled {
                // Child is still ours and unreaped, so the process-group ID cannot be recycled.
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                cancelled = true;
            }
            if let Some(s) = child.try_wait()? {
                use std::os::unix::process::ExitStatusExt;
                last_status = Some(s.code().unwrap_or_else(|| 128 + s.signal().unwrap_or(0)));
            }
        }
        if count == 0 {
            thread::sleep(Duration::from_millis(40))
        }
    }
}
fn finish(dir: &Path, result: Value) -> Result<()> {
    fs::write(dir.join("result.tmp"), serde_json::to_vec(&result)?)?;
    Ok(fs::rename(dir.join("result.tmp"), dir.join("result"))?)
}
fn status(dir: &Path) -> Result<Value> {
    let lease = File::open(dir.join("lease"))?;
    let idle = locked(&lease);
    match fs::read(dir.join("result")) {
        Ok(bytes) => Ok(serde_json::from_slice(&bytes)?),
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            Ok(json!({"state":if idle{"unknown"}else{"running"}}))
        }
        Err(e) => Err(e.into()),
    }
}
fn dispatch(request: Request) -> Result<Value> {
    match request {
        Request::Hello => Ok(
            json!({"protocol":1,"os":env::consts::OS,"arch":env::consts::ARCH,"features":["snapshot_jobs","offset_logs","artifact_chunks","sha256"]}),
        ),
        Request::Hash { root, path } => {
            Ok(json!({"hash":format!("{:x}",Sha256::digest(content(&root,&path)?.0))}))
        }
        Request::Start {
            id,
            root,
            sources,
            command,
            artifacts,
        } => begin(id, root, sources, command, artifacts),
        Request::Cancel { id } => {
            let dir = job(&id)?;
            let state = status(&dir)?;
            if state["state"] == "running" {
                File::create(dir.join("cancel"))?;
            }
            Ok(state)
        }
        Request::Read { id, offset } => {
            let dir = job(&id)?;
            let mut reply = status(&dir)?;
            let mut f = File::open(dir.join("log"))?;
            let size = f.metadata()?.len();
            if offset > size {
                return Err("offset exceeds log".into());
            }
            f.seek(SeekFrom::Start(offset))?;
            let mut buf = Vec::new();
            f.take((size - offset).min(CHUNK as u64))
                .read_to_end(&mut buf)?;
            reply["snapshotRoot"] = json!(dir.join("source"));
            reply["bytes"] = json!(STANDARD.encode(&buf));
            reply["next"] = json!(offset + buf.len() as u64);
            reply["size"] = json!(size);
            Ok(reply)
        }
        Request::Artifact { id, path, offset } => {
            let dir = job(&id)?;
            if status(&dir)?["state"] != "finished" {
                return Err("job unfinished".into());
            }
            let allowed: Vec<String> = serde_json::from_slice(&fs::read(dir.join("artifacts"))?)?;
            if !allowed.contains(&path) {
                return Err("undeclared artifact".into());
            }
            let (bytes, _) = content(dir.join("source").to_str().ok_or("invalid root")?, &path)?;
            let start = usize::try_from(offset)?;
            if start > bytes.len() {
                return Err("invalid offset".into());
            }
            Ok(
                json!({"hash":format!("{:x}",Sha256::digest(&bytes)),"size":bytes.len(),"bytes":STANDARD.encode(&bytes[start..(start+CHUNK).min(bytes.len())])}),
            )
        }
    }
}
fn serve() -> Result<()> {
    let mut input = io::stdin().lock();
    let mut head = [0u8; 5];
    input.read_exact(&mut head)?;
    let len = u32::from_be_bytes(head[1..].try_into()?) as usize;
    if head[0] != 1 || len > FRAME {
        return Err("invalid frame".into());
    }
    let mut body = vec![0; len];
    input.read_exact(&mut body)?;
    let response = match dispatch(serde_json::from_slice(&body)?) {
        Ok(v) => v,
        Err(e) => json!({"error":e.to_string()}),
    };
    let bytes = serde_json::to_vec(&response)?;
    let mut out = io::stdout().lock();
    out.write_all(&[1])?;
    out.write_all(&(bytes.len() as u32).to_be_bytes())?;
    out.write_all(&bytes)?;
    Ok(())
}
fn main() {
    unsafe {
        libc::umask(0o077);
    }
    let result = match env::args().nth(1).as_deref() {
        Some("stdio") => serve(),
        Some("worker") => job(&env::args().nth(2).unwrap_or_default())
            .and_then(|dir| worker(&dir).or_else(|_| finish(&dir, json!({"state":"unknown"})))),
        _ => Err("use stdio".into()),
    };
    if result.is_err() {
        eprintln!("Helper request failed.");
        std::process::exit(1)
    }
}
