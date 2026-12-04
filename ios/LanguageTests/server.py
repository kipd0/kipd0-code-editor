"""Run the production LSP client over pinned OpenSSH with a disposable Rust crate."""
import base64
import hashlib
import os
from pathlib import Path
import pwd
import shutil
import socket
import subprocess
import sys
import time

folder, executable = map(Path, sys.argv[1:])
for name in ("identity", "host"):
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", folder/name], check=True)
blob = base64.b64decode((folder/"host.pub").read_text().split()[1])
pin = base64.b64encode(hashlib.sha256(blob).digest()).decode()
crate = folder/"Rust 'project"
(crate/"src").mkdir(parents=True)
(crate/"Cargo.toml").write_text('[package]\nname="test_crate"\nversion="0.1.0"\nedition="2021"\n')
(crate/"src/other.rs").write_text("pub fn other() -> i32 { super::square(3) }\n")
(crate/"src/main.rs").write_text("mod other;\nfn square(x: i32) -> i32 { x*x }\nfn main() { let _ = square(2) + other::other(); }\n")
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
config = folder/"sshd.conf"
toolbin = Path(shutil.which("rust-analyzer")).parent
config.write_text(f"""ListenAddress 127.0.0.1
Port {port}
HostKey {folder}/host
AuthorizedKeysFile {folder}/identity.pub
PidFile {folder}/sshd.pid
StrictModes no
UsePAM no
PasswordAuthentication no
SetEnv PATH={toolbin}:/usr/bin:/bin RUSTUP_HOME={os.environ.get('RUSTUP_HOME', Path.home()/'.rustup')}
""")
daemon = subprocess.Popen(["/usr/sbin/sshd", "-D", "-f", config])
try:
    for _ in range(100):
        try:
            socket.create_connection(("127.0.0.1", port), .1).close()
            break
        except OSError:
            time.sleep(.05)
    subprocess.run([executable, str(port), pwd.getpwuid(os.getuid()).pw_name, pin,
                    folder/"identity", crate], check=True, timeout=150)
finally:
    daemon.terminate()
    daemon.wait(timeout=5)
