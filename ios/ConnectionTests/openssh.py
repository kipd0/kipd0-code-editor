"""Exercise the production bridge with an isolated, loopback-only OpenSSH daemon."""
import argparse
import base64
import contextlib
import ctypes as c
import hashlib
import os
import pathlib
import pwd
import queue
import shlex
import resource
import select
import statistics
import socket
import shutil
import socketserver
import subprocess
import tempfile
import time
import secrets
import threading

import paramiko

HERE = pathlib.Path(__file__).resolve().parent
USER = pwd.getpwuid(os.getuid()).pw_name.encode()
P, S, I, N = c.c_void_p, c.c_char_p, c.c_int, c.c_size_t
OUT = c.CFUNCTYPE(None, P, P, N, I)
IN = c.CFUNCTYPE(N, P, P, N, c.POINTER(I), c.POINTER(I))
ENTRY = c.CFUNCTYPE(I, P, S, I)


@contextlib.contextmanager
def slow_link(port, connections=None):
    """Pace real encrypted client traffic to 96 KiB/s on a separate loopback port."""
    class Forward(socketserver.BaseRequestHandler):
        def handle(self):
            with socket.create_connection(('127.0.0.1', port), timeout=10) as target:
                if connections is not None:
                    connections.append(self.request)
                for stream in (self.request, target):
                    stream.settimeout(10)
                while True:
                    ready, _, _ = select.select([self.request, target], [], [], 10)
                    if not ready:
                        return
                    for stream in ready:
                        block = stream.recv(8192)
                        if not block:
                            return
                        if stream is self.request:
                            time.sleep(len(block) / (96 * 1024))
                            target.sendall(block)
                        else:
                            self.request.sendall(block)

    with socketserver.ThreadingTCPServer(('127.0.0.1', 0), Forward) as relay:
        thread = threading.Thread(target=relay.serve_forever)
        thread.start()
        try:
            yield relay.server_address[1]
        finally:
            relay.shutdown()
            thread.join()


def verify(folder, sync_driver):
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

    # A second SSH server lets us observe credential delivery and optional SSH
    # exit-status messages without changing any host accounts or PAM configuration.
    password = secrets.token_urlsafe(24).encode()
    attempts = []

    class PasswordServer(paramiko.ServerInterface):
        def check_auth_password(self, username, offered):
            attempts.append(offered.encode() == password)
            return paramiko.AUTH_SUCCESSFUL if username == 'tester' and attempts[-1] else paramiko.AUTH_FAILED

        def check_channel_request(self, kind, chanid):
            return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

        def check_channel_exec_request(self, channel, request):
            return request == b'no-status'

    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        listener.listen()
        listener.settimeout(12)
        host_key = paramiko.RSAKey.generate(2048)
        server_errors = []

        def serve():
            try:
                sock, _ = listener.accept()
                with paramiko.Transport(sock) as transport:
                    transport.add_server_key(host_key)
                    transport.start_server(server=PasswordServer())
                    channel = transport.accept(timeout=12)
                    assert channel and channel.recv(1) == b''
                    channel.close()
            except Exception as error:
                server_errors.append(error)

        worker = threading.Thread(target=serve, daemon=True)
        worker.start()
        client = new()
        try:
            got = c.create_string_buffer(32)
            assert connect(client, b'127.0.0.1', listener.getsockname()[1], got) is None
            assert got.raw == hashlib.sha256(host_key.asbytes()).digest()
            assert auth(client, bytes(32), b'tester', password, 0) and attempts == []
            assert auth(client, got, b'tester', b'wrong', 0)
            assert auth(client, got, b'tester', password, 0) is None and attempts == [False, True]
            status = I(-1)
            assert command(client, b'no-status', 0, c.byref(status), OUT(), IN(), None)
        finally:
            free(client)
            worker.join(15)
        assert not worker.is_alive() and not server_errors, server_errors
        print('PASS password rejection/acceptance, no login before pin match, absent exit status')

    for key in ['host', 'identity']:
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', folder/key], check=True)
    fingerprint = hashlib.sha256(base64.b64decode((folder/'host.pub').read_bytes().split()[1])).digest()
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    if sync_driver:
        install = folder/'.local/bin/kipd0-helper'
        install.parent.mkdir(parents=True)
        shutil.copy2(os.environ['BUILD_TEST_HELPER'], install)
    conf = folder/'sshd.conf'
    conf.write_text(f'''ListenAddress 127.0.0.1
Port {port}
HostKey {folder}/host
SetEnv HOME={folder}
AuthorizedKeysFile {folder}/identity.pub
PidFile {folder}/sshd.pid
StrictModes no
UsePAM no
PasswordAuthentication no
Subsystem sftp internal-sftp
''')
    # Bound the disposable SFTP process so an interrupted upload is reproducible.
    def bound_server_files():
        resource.setrlimit(resource.RLIMIT_FSIZE, (1024*1024, 1024*1024))

    daemon = subprocess.Popen(['/usr/sbin/sshd', '-D', '-e', '-f', conf], preexec_fn=bound_server_files)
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
        def session(ssh_port=port):
            client = new()
            assert client
            try:
                got = c.create_string_buffer(32)
                assert connect(client, b'127.0.0.1', ssh_port, got) is None
                assert got.raw == fingerprint
                yield client
            finally:
                free(client)

        key = (folder/'identity').read_bytes()
        ready_type = c.CFUNCTYPE(None, P, I)
        forward = bind('ws_forward', S, P, I, ready_type, P)
        with session() as client, socket.socket() as web:
            assert auth(client, fingerprint, USER, key, 1) is None
            web.bind(('127.0.0.1', 0))
            web.listen()
            opened = threading.Event()
            ports = []

            @ready_type
            def ready(_, local):
                ports.append(local)
                opened.set()

            worker = threading.Thread(target=forward, args=(client, web.getsockname()[1], ready, None))
            worker.start()
            try:
                assert opened.wait(5)
                with socket.create_connection(('127.0.0.1', ports[0]), 5) as browser:
                    browser.sendall(b'GET / HTTP/1.0\r\n\r\n')
                    web.settimeout(5)
                    remote, _ = web.accept()
                    with remote:
                        remote.settimeout(5)
                        assert remote.recv(1024).startswith(b'GET /')
                        remote.sendall(b'HTTP/1.0 200 OK\r\n\r\npreview')
                    with browser.makefile('rb') as reply:
                        assert reply.read().endswith(b'preview')
                # Hold one stream open while a second HTTP asset connects.
                with socket.create_connection(('127.0.0.1', ports[0]), 5) as first, web.accept()[0] as a:
                    with socket.create_connection(('127.0.0.1', ports[0]), 5) as second, web.accept()[0] as b:
                        a.settimeout(5)
                        b.settimeout(5)
                        a.shutdown(socket.SHUT_WR)
                        assert first.recv(1) == b''
                        first.sendall(b'after EOF')
                        first.shutdown(socket.SHUT_WR)
                        assert a.makefile('rb').read() == b'after EOF'
                        second.sendall(b'asset')
                        assert b.recv(5) == b'asset'
            finally:
                cancel(client)
                worker.join(5)
            assert not worker.is_alive()
            assert socket.socket().connect_ex(('127.0.0.1', ports[0])) != 0
            print('PASS direct-tcpip HTTP response and listener cancellation')
        # Sever the encrypted TCP connection while the preview is idle.
        connections = []
        with slow_link(port, connections) as relay, session(relay) as client:
            assert auth(client, fingerprint, USER, key, 1) is None
            opened.clear()
            worker = threading.Thread(target=forward, args=(client, 3000, ready, None))
            worker.start()
            try:
                assert opened.wait(5)
                connections[0].shutdown(socket.SHUT_RDWR)
                worker.join(10)
                assert not worker.is_alive()
                with socket.socket() as probe:
                    assert probe.connect_ex(('127.0.0.1', ports[-1])) != 0
            finally:
                cancel(client)
                worker.join(5)
            print('PASS idle preview listener closes after SSH connection loss')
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
            # Emit readiness from the foreground job itself. A marker from the
            # interactive shell can precede tcsetpgrp and send Ctrl+C to bash.
            lines = [b"""stty size; sh -c 'printf "\\123\\111\\107\\116\\101\\114"; exec sleep 30'\n"""]
            interrupted = False
            started = time.monotonic()

            @IN
            def send(_, buf, size, cols, rows):
                nonlocal interrupted
                if not lines:
                    if interrupted or b'SIGNAL' not in streams[0]:
                        return 0
                    interrupted = True
                    lines.extend([b'exit 17\n', b'\x03'])
                cols[0], rows[0] = 90, 35
                data = lines.pop()
                c.memmove(buf, data, len(data))
                return len(data)

            assert command(client, None, 1, c.byref(status), out, send, None) is None
            assert b'35 90' in streams[0] and interrupted and status.value == 17 and time.monotonic()-started < 10, streams[0]
            # Queue input from another thread while the SSH worker sleeps in poll.
            # Compare the timeout fallback with the descriptor used by the app.
            wake_command = bind('ws_command_wake', S, P, S, I, c.POINTER(I), OUT, IN, P, I)
            for use_wake in (False, True):
                reader, writer = os.pipe()
                idle = threading.Event()
                echoed = threading.Event()
                pending_keys = []
                received = bytearray()
                samples = []

                @IN
                def read_input(_, buf, size, cols, rows):
                    if not pending_keys:
                        idle.set()
                        return 0
                    data = pending_keys.pop(0)
                    c.memmove(buf, data, len(data))
                    return len(data)

                @OUT
                def receive(_, buf, size, stream):
                    received.extend(c.string_at(buf, size))
                    if b'LATENCY' in received:
                        received.clear()
                        echoed.set()

                def type_lines():
                    for _ in range(10):
                        if not idle.wait(3):
                            break
                        time.sleep(.007)
                        started = time.monotonic()
                        pending_keys.append(b'# LATENCY\n')
                        if use_wake:
                            os.write(writer, b'x')
                        if not echoed.wait(3):
                            break
                        samples.append(1000 * (time.monotonic() - started))
                        echoed.clear()
                        idle.clear()
                        # Let remaining prompt output settle before the next key.
                        time.sleep(.03)
                        idle.set()
                    pending_keys.append(b'exit\n')
                    os.write(writer, b'x')

                producer = threading.Thread(target=type_lines)
                producer.start()
                try:
                    assert wake_command(client, None, 1, c.byref(status), receive, read_input,
                                        None, reader if use_wake else -1) is None
                    producer.join()
                    assert len(samples) == 10
                    print(f'PTY loopback median enqueue-to-echo ({use_wake=}) {statistics.median(samples):.2f} ms')
                finally:
                    os.close(reader)
                    os.close(writer)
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
            timer = threading.Timer(.25, cancel, [client])
            timer.start()
            try:
                assert command(client, b'sleep 20', 0, c.byref(status), out, IN(), None)
            finally:
                timer.join()
            print('PASS fingerprint, changed pin, rejected key, key auth, exec streams/status, PTY input/resize, SFTP binary round trip, no overwrite, traversal/symlink refusal, size limit and cancellation')
        with session() as client:
            assert auth(client, fingerprint, USER, key, 1) is None
            payload = bytes(2*1024*1024)
            assert files(client, os.fsencode(root), b'interrupted', 2, payload, len(payload), entry, out, None)
            assert not (root/'interrupted').exists()
            print('PASS interrupted upload left destination unpublished')
        # Hold the first renderer acknowledgement. A simulated key must
        # reach the real foreground PTY before we let any more output through.
        with session() as client:
            assert auth(client, fingerprint, USER, key, 1) is None
            ready_type = c.CFUNCTYPE(I, P)
            flow = bind('ws_command_flow', S, P, S, I, c.POINTER(I), OUT, IN, P, I, ready_type)
            gate = threading.Event()
            gate.set()
            keys, chunks = queue.SimpleQueue(), queue.SimpleQueue()
            marker = folder/'terminal-input'
            text = (
                'stty -echo; printf "WAITING\\n"; IFS= read -r line; '
                f'{{ printf "%s\\n" "$line"; stty size; }} > {shlex.quote(str(marker))}; '
                'printf "ECHO:%s\\n" "$line"; exit 23'
            ).encode()
            status = I(-1)
            results = []
            reader, writer = os.pipe()

            @ready_type
            def can_read(_):
                return gate.is_set()

            @OUT
            def render(_, buf, size, stream):
                gate.clear()
                chunks.put(c.string_at(buf, size))

            @IN
            def read_keys(_, buf, size, cols, rows):
                try:
                    data = keys.get_nowait()
                except queue.Empty:
                    return 0
                cols[0], rows[0] = 100, 32
                c.memmove(buf, data, len(data))
                return len(data)

            def acknowledge():
                gate.set()
                os.write(writer, b'x')

            def run_terminal():
                results.append(flow(client, text, 2, c.byref(status), render, read_keys, None, reader, can_read))

            worker = threading.Thread(target=run_terminal)
            worker.start()
            try:
                screen = chunks.get(timeout=5)
                while b'WAITING' not in screen and len(screen) < 1024:
                    acknowledge()
                    screen += chunks.get(timeout=5)
                assert b'WAITING' in screen
                keys.put(b'typing while rendering\n')
                os.write(writer, b'x')
                deadline = time.monotonic() + 3
                expected = b'typing while rendering\n32 100\n'
                observed = b''
                while time.monotonic() < deadline and observed != expected:
                    if marker.exists():
                        observed = marker.read_bytes()
                    time.sleep(.01)
                assert observed == expected, ('Input or resize stalled behind the renderer', observed)
                assert chunks.empty() and worker.is_alive(), 'Output escaped renderer flow control'

                deadline = time.monotonic() + 5
                acknowledge()
                while worker.is_alive() and time.monotonic() < deadline:
                    try:
                        screen += chunks.get(timeout=.1)
                        assert worker.is_alive(), 'PTY exited before the last render acknowledgement'
                        acknowledge()
                    except queue.Empty:
                        continue
                worker.join(1)
                assert not worker.is_alive() and results == [None] and status.value == 23
                assert b'ECHO:typing while rendering' in screen
            finally:
                cancel(client)
                worker.join(5)
                os.close(reader)
                os.close(writer)
            print('PASS PTY accepts input and resize while rendering is stalled, preserves output order and waits for final acknowledgement')
        if sync_driver:
            with slow_link(port) as slow_port:
                subprocess.run([sync_driver, str(folder), str(port), USER.decode(), str(slow_port)], check=True)
    finally:
        daemon.terminate()
        daemon.wait()


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--sync-driver', type=pathlib.Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        verify(pathlib.Path(temp), args.sync_driver)
