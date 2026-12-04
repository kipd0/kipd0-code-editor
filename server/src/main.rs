// A per-request SSH executable and detached job supervisor.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::os::fd::{FromRawFd, OwnedFd};
use std::{
    env,
    ffi::CString,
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
    Hashes {
        root: String,
        paths: Vec<String>,
    },
    Start {
        id: String,
        root: String,
        sources: Vec<(String, String)>,
        command: String,
        artifacts: Vec<String>,
        #[serde(default)]
        parser: String,
        #[serde(default)]
        directory: String,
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
// Directory traversal needs search permission, not permission to list the directory.
// O_PATH + openat also avoids reopening the descriptor through /proc/self/fd.
fn open_file(root: &str, path: &str) -> Result<File> {
    if !valid(path) || !root.starts_with('/') || !valid(&root[1..]) {
        return Err("invalid path".into());
    }
    let directory_flags = libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let raw = unsafe { libc::open(b"/\0".as_ptr().cast(), directory_flags) };
    if raw < 0 {
        return Err(io::Error::last_os_error().into());
    }
    // Each successful open transfers ownership of a fresh descriptor to File.
    let mut fd = unsafe { File::from_raw_fd(raw) };
    let full = format!("{}/{}", &root[1..], path);
    let mut parts = full.split('/').peekable();
    while let Some(part) = parts.next() {
        let name = CString::new(part)?;
        let flags = if parts.peek().is_some() {
            directory_flags
        } else {
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC
        };
        let raw = unsafe { libc::openat(fd.as_raw_fd(), name.as_ptr(), flags) };
        if raw < 0 {
            return Err(io::Error::last_os_error().into());
        }
        fd = unsafe { File::from_raw_fd(raw) };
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
    let dir = fs::canonicalize(home)?.join(".kipd0-jobs-v1");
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
    parser: String,
    directory: String,
) -> Result<Value> {
    if !matches!(parser.as_str(), "" | "Off" | "Rust" | "Java")
        || (!directory.is_empty() && !valid(&directory))
        || sources.len() > 10000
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
        let names: Vec<_> = sources.iter().map(|(path, _)| path).collect();
        fs::write(
            dir.join("diagnostic-inputs"),
            serde_json::to_vec(&(parser, directory, names))?,
        )?;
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
    let started = std::time::Instant::now();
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
                    json!({"state":if cancelled{"cancelled"}else{"finished"},"exit":status,"truncated":truncated,"seconds":started.elapsed().as_secs_f64()}),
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
            let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
            let rc = unsafe {
                libc::waitid(
                    libc::P_PID,
                    child.id(),
                    &mut info,
                    libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
                )
            };
            if rc < 0 {
                return Err(io::Error::last_os_error().into());
            }
            if unsafe { info.si_pid() } != 0 {
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                let s = child.wait()?;
                use std::os::unix::process::ExitStatusExt;
                last_status = Some(s.code().unwrap_or_else(|| 128 + s.signal().unwrap_or(0)));
            }
        }
        if count == 0 {
            thread::sleep(Duration::from_millis(40))
        }
    }
}
// Parse only known compiler location lines, and only link files in the reviewed snapshot.
fn locations(dir: &Path) -> Result<Vec<Value>> {
    let (parser, working, sources): (String, String, std::collections::HashSet<String>) =
        serde_json::from_slice(&fs::read(dir.join("diagnostic-inputs"))?)?;
    let mut hits = Vec::new();
    if parser != "Rust" && parser != "Java" {
        return Ok(hits);
    }
    let mut bytes = Vec::new();
    File::open(dir.join("log"))?
        .take(FILE_LIMIT)
        .read_to_end(&mut bytes)?;
    let root = dir.join("source");
    let mut budget = 12000;
    for raw in String::from_utf8_lossy(&bytes).lines() {
        let fields = if parser == "Rust" {
            raw.trim()
                .strip_prefix("--> ")
                .and_then(|s| s.rsplit_once(':'))
                .and_then(|(s, _)| s.rsplit_once(':'))
        } else {
            raw.trim()
                .split_once(':')
                .and_then(|(path, rest)| rest.split_once(':').map(|(line, _)| (path, line)))
                .filter(|(p, _)| p.ends_with(".java"))
        };
        let Some((name, line)) = fields else { continue };
        let Ok(line) = line.parse::<u32>() else {
            continue;
        };
        let local = if Path::new(name).is_absolute() {
            let Ok(rel) = Path::new(name).strip_prefix(&root) else {
                continue;
            };
            rel.to_path_buf()
        } else {
            Path::new(&working).join(name.trim_start_matches("./"))
        };
        let Some(path) = local.to_str() else { continue };
        if line == 0 || !sources.contains(path) {
            continue;
        }
        let hit = json!({"path":path,"line":line});
        if hits.contains(&hit) {
            continue;
        }
        let size = serde_json::to_vec(&hit)?.len();
        if size > budget || hits.len() >= 100 {
            break;
        }
        hits.push(hit);
        budget -= size;
    }
    Ok(hits)
}
fn finish(dir: &Path, mut result: Value) -> Result<()> {
    if result["state"] == "finished" {
        result["locations"] = json!(locations(dir)?);
    }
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
        Request::Hello => {
            let path = env::var_os("PATH").unwrap_or_default();
            let tools: Vec<_> = [
                "rustc", "cargo", "javac", "java", "cc", "clang", "swift", "python3", "node",
            ]
            .into_iter()
            .filter(|name| {
                env::split_paths(&path).any(|dir| {
                    dir.join(name)
                        .metadata()
                        .is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0)
                })
            })
            .collect();
            Ok(
                json!({"protocol":1,"os":env::consts::OS,"arch":env::consts::ARCH,
                "processors":thread::available_parallelism()?.get(),"tools":tools,"maxJobs":2,
                "features":["snapshot_jobs","offset_logs","artifact_chunks","sha256","batch_sha256"]}),
            )
        }
        Request::Hashes { root, paths } => {
            if paths.len() > 16 {
                return Err("hash batch limit".into());
            }
            let mut hashes = Vec::with_capacity(paths.len());
            for path in paths {
                hashes.push(format!("{:x}", Sha256::digest(content(&root, &path)?.0)));
            }
            Ok(json!({"hashes":hashes}))
        }
        Request::Hash { root, path } => {
            Ok(json!({"hash":format!("{:x}",Sha256::digest(content(&root,&path)?.0))}))
        }
        Request::Start {
            id,
            root,
            sources,
            command,
            artifacts,
            parser,
            directory,
        } => begin(id, root, sources, command, artifacts, parser, directory),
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
            let root = dir.join("source");
            let mut file = open_file(root.to_str().ok_or("invalid root")?, &path)?;
            let size = file.metadata()?.len();
            if offset > size || size > FILE_LIMIT {
                return Err("invalid artifact range".into());
            }
            let mut reply = json!({"size":size});
            if offset == 0 {
                let mut hasher = Sha256::new();
                let count = io::copy(&mut (&mut file).take(FILE_LIMIT + 1), &mut hasher)?;
                if count != size {
                    return Err("artifact changed".into());
                }
                reply["hash"] = json!(format!("{:x}", hasher.finalize()));
            }
            file.seek(SeekFrom::Start(offset))?;
            let mut buf = vec![0; (size - offset).min(CHUNK as u64) as usize];
            file.read_exact(&mut buf)?;
            reply["bytes"] = json!(STANDARD.encode(&buf));
            Ok(reply)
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
