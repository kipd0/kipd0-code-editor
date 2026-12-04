"""Exercise protocol v1 over independent, host-key-pinned OpenSSH sessions."""
import base64
import hashlib
import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import tempfile
import time
import uuid

binary = Path(__file__).resolve().parent / "target/debug/kipd0-helper"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for key in ["host", "identity"]:
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", root/key], check=True)
    (root/"known").write_text("fixture " + (root/"host.pub").read_text())
    config = root/"sshd.conf"
    config.write_text(f"HostKey {root}/host\nAuthorizedKeysFile {root}/identity.pub\nStrictModes no\nUsePAM no\n")
    ssh = ["ssh", "-F", "/dev/null", "-T", "-o", f"ProxyCommand=/usr/sbin/sshd -i -f {config}",
           "-o", f"UserKnownHostsFile={root}/known", "-o", "StrictHostKeyChecking=yes",
           "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-i", root/"identity", "fixture",
           f"HOME={shlex.quote(tmp)} {shlex.quote(str(binary))} stdio"]

    def rpc(op, **fields):
        body = json.dumps(dict(op=op, **fields)).encode()
        reply = subprocess.run(ssh, input=struct.pack(">BI", 1, len(body))+body,
                               check=True, capture_output=True, timeout=15).stdout
        assert struct.unpack(">BI", reply[:5]) == (1, len(reply)-5)
        return json.loads(reply[5:])

    capabilities = rpc("hello")
    assert capabilities["protocol"] == 1 and capabilities["maxJobs"] == 2 and capabilities["processors"] >= 1
    for frame in [b"\x02\0\0\0\0", struct.pack(">BI", 1, 1048577), b"\x01\0\0\0\x04{}"]:
        assert subprocess.run(ssh, input=frame, capture_output=True, timeout=5).returncode != 0

    (root/"hello.rs").write_text('fn main(){println!("snapshot");}')
    (root/"link").symlink_to("hello.rs")
    digest = hashlib.sha256((root/"hello.rs").read_bytes()).hexdigest()
    assert rpc("hash", root=tmp, path="hello.rs")["hash"] == digest
    assert rpc("hashes", root=tmp, paths=["hello.rs"])["hashes"] == [digest]
    assert "error" in rpc("hashes", root=tmp, paths=["hello.rs"] * 17)
    # Android/Termux can search a directory without being allowed to list it.
    # Reproduce that distinction over the actual helper SSH protocol.
    parent = root / "search-only"
    project = parent / "project"
    project.mkdir(parents=True)
    (project / "source.rs").write_bytes(b"search-only ancestor")
    (parent / "alias").symlink_to("project")
    (project / "link").symlink_to("source.rs")
    search_digest = hashlib.sha256((project / "source.rs").read_bytes()).hexdigest()
    parent.chmod(0o100)
    try:
        assert rpc("hash", root=str(project), path="source.rs")["hash"] == search_digest
        assert rpc("hashes", root=str(project), paths=["source.rs"])["hashes"] == [search_digest]
        assert "error" in rpc("hash", root=str(parent / "alias"), path="source.rs")
        assert "error" in rpc("hash", root=str(project), path="link")
    finally:
        parent.chmod(0o700)
    os.link(root/"hello.rs", root/"alias")
    assert "error" in rpc("hash", root=tmp, path="alias")
    (root/"alias").unlink()
    for path in ["../hello.rs", "/etc/passwd", "link"]:
        assert "error" in rpc("hash", root=tmp, path=path)
    # The SSH session may not put a user-installed compiler on PATH.
    import shutil
    compiler = shlex.quote(os.getenv("BUILD_TEST_RUSTC") or shutil.which("rustc"))
    args = dict(root=tmp, sources=[["hello.rs", digest]], artifacts=["output", "link"],
                command=f"sleep 1; {compiler} hello.rs && ./hello | tee output && ln -s output link && exit 7")
    job = uuid.uuid4().hex
    assert rpc("start", id=job, **args)["state"] == "running"
    assert "error" in rpc("start", id=job, **args)
    (root/"hello.rs").write_text("changed after disconnect")
    def wait(job):
        for _ in range(50):
            reply = rpc("read", id=job, offset=0)
            if reply["state"] != "running":
                return reply
            time.sleep(.1)
        raise AssertionError("job still running")
    result = wait(job)
    assert result.get("exit") == 7, result
    assert base64.b64decode(rpc("read", id=job, offset=4)["bytes"]) == b"shot\n"
    artifact = rpc("artifact", id=job, path="output", offset=0)
    assert hashlib.sha256(base64.b64decode(artifact["bytes"])).hexdigest() == artifact["hash"]
    for path in ["hello.rs", "link", "../output"]:
        assert "error" in rpc("artifact", id=job, path=path, offset=0)
    job = uuid.uuid4().hex
    assert "error" in rpc("start", id=job, **args)  # stale snapshot
    args.update(sources=[], command="sleep 30")
    assert rpc("start", id=job, **args)["state"] == "running"
    rpc("cancel", id=job)
    assert wait(job)["state"] == "cancelled"
    # Exercise the retained log limit, structured location validation and concurrent job cap.
    (root/"hello.rs").write_text("fn main() { missing(); }")
    args.update(sources=[["hello.rs", hashlib.sha256((root/"hello.rs").read_bytes()).hexdigest()]],
                command=f"{compiler} hello.rs", parser="Rust")
    job = uuid.uuid4().hex
    rpc("start", id=job, **args)
    result = wait(job)
    assert result["exit"] == 1 and result["locations"] == [{"path":"hello.rs","line":1}], result
    job = uuid.uuid4().hex
    args.update(sources=[], command="head -c 9000000 /dev/zero")
    rpc("start", id=job, **args)
    result = wait(job)
    assert result["truncated"] and result["size"] == 8*1024*1024
    args.update(command="sleep 30")
    active = [uuid.uuid4().hex for _ in range(2)]
    for job in active:
        assert rpc("start", id=job, **args)["state"] == "running"
    assert "error" in rpc("start", id=uuid.uuid4().hex, **args)
    for job in active:
        rpc("cancel", id=job)
        assert wait(job)["state"] == "cancelled"
    print("PASS structured Rust diagnostics, batch bounds, hard-link rejection, log cap and job admission")
    print("PASS pinned OpenSSH: framing, hash, snapshot, disconnect, log offsets, exit, artifacts, cancellation")
