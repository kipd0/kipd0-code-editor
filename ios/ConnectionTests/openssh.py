"""Exercise the production bridge with an isolated, loopback-only OpenSSH daemon."""
import base64
import contextlib
import ctypes as c
import hashlib
import os
import pathlib
import pwd
import socket
import subprocess
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
USER = pwd.getpwuid(os.getuid()).pw_name.encode()
P, S, I, N = c.c_void_p, c.c_char_p, c.c_int, c.c_size_t
OUT = c.CFUNCTYPE(None, P, P, N, I)
IN = c.CFUNCTYPE(N, P, P, N, c.POINTER(I), c.POINTER(I))
ENTRY = c.CFUNCTYPE(I, P, S, I)


def verify(folder):
    so = folder / 'bridge.so'
    subprocess.run(['cc', '-shared', '-fPIC', '-Wall', '-Werror', str(HERE.parent/'Connections/SSH.c'),
                    '-lssh2', '-lpthread', '-o', so], check=True)
    lib = c.CDLL(str(so))

    def bind(name, result, *args):
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = result, args
        return fn

    new = bind('ws_new', P)
    free = bind('ws_free', None, P)
    cancel = bind('ws_cancel', None, P)
    connect = bind('ws_connect', S, P, S, I, P)
    auth = bind('ws_auth', S, P, P, S, S, I)
    command = bind('ws_command', S, P, S, I, c.POINTER(I), OUT, IN, P)
    files = bind('ws_files', S, P, S, S, I, P, N, ENTRY, OUT, P)

    for key in ['host', 'identity']:
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', folder/key], check=True)
    fingerprint = hashlib.sha256(base64.b64decode((folder/'host.pub').read_bytes().split()[1])).digest()
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    conf = folder/'sshd.conf'
    conf.write_text(f'''ListenAddress 127.0.0.1
Port {port}
HostKey {folder}/host
AuthorizedKeysFile {folder}/identity.pub
PidFile {folder}/sshd.pid
StrictModes no
UsePAM no
PasswordAuthentication no
Subsystem sftp internal-sftp
''')
    daemon = subprocess.Popen(['/usr/sbin/sshd', '-D', '-e', '-f', conf])
    try:
        for _ in range(60):
            if daemon.poll() is not None:
                raise RuntimeError('sshd exited during startup')
            try:
                socket.create_connection(('127.0.0.1', port), .15).close()
                break
            except OSError:
                time.sleep(.05)

        @contextlib.contextmanager
        def session():
            client = new()
            assert client
            try:
                got = c.create_string_buffer(32)
                assert connect(client, b'127.0.0.1', port, got) is None
                assert got.raw == fingerprint
                yield client
            finally:
                free(client)

        key = (folder/'identity').read_bytes()
        with session() as client:
            assert auth(client, bytes(32), USER, key, 1)
            assert auth(client, fingerprint, USER, b'invalid', 1)
        with session() as client:
            assert auth(client, fingerprint, USER, key, 1) is None
            streams = [bytearray(), bytearray()]
            out = OUT(lambda _, p, n, i: streams[i].extend(c.string_at(p, n)))
            status = I(-1)
            assert command(client, b'printf hello; printf error >&2; exit 7', 0,
                           c.byref(status), out, IN(), None) is None
            assert status.value == 7 and streams == [b'hello', b'error']
            lines = [b'stty size; exit\n']

            @IN
            def send(_, buf, size, cols, rows):
                if not lines:
                    return 0
                cols[0], rows[0] = 90, 35
                data = lines.pop()
                c.memmove(buf, data, len(data))
                return len(data)

            assert command(client, None, 1, c.byref(status), out, send, None) is None
            assert b'35 90' in streams[0], streams[0]
            root = folder/'files'
            root.mkdir()
            (root/'sub').mkdir()
            (root/'link').symlink_to(folder)
            names = []
            entry = ENTRY(lambda _, name, directory: names.append((name, directory)) or 0)

            def transfer(path, mode, data=b''):
                return files(client, os.fsencode(root), path, mode, data, len(data), entry, out, None)

            data = bytes(range(256))*300
            assert transfer(b'sub/new', 2, data) is None
            assert transfer(b'sub/new', 2, b'replace') and (root/'sub/new').read_bytes() == data
            streams[0].clear()
            assert transfer(b'sub/new', 1) is None and streams[0] == data
            assert transfer(b'', 0) is None and names == [(b'sub', 1)]
            for path in [b'../host', b'/host', b'link/host', b'sub/../host', b'CON', b'sub//x', b'a:b']:
                assert transfer(path, 2, data), path
            assert not list(root.rglob('.kipd0-*'))
            (root/'large').write_bytes(bytes(8*1024*1024+1))
            assert transfer(b'large', 1)
            import threading
            timer = threading.Timer(.25, cancel, [client])
            timer.start()
            try:
                assert command(client, b'sleep 20', 0, c.byref(status), out, IN(), None)
            finally:
                timer.join()
            print('PASS fingerprint, changed pin, rejected key, key auth, exec streams/status, PTY input/resize, SFTP binary round trip, no overwrite, traversal/symlink refusal, size limit and cancellation')
    finally:
        daemon.terminate()
        daemon.wait()


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as temp:
        verify(pathlib.Path(temp))
