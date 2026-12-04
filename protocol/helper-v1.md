# SSH helper protocol v1

The client opens one authenticated SSH exec channel per request, runs the fixed command `exec "$HOME/.local/bin/kipd0-helper" stdio`, writes one binary frame and sends EOF. There is no terminal allocation. The first byte is the version (1), followed by a four-byte unsigned big-endian UTF-8 JSON length and exactly that many payload bytes. The request limit is 1 MiB. The app accepts one response frame under 65,536 bytes including header and requires a successful SSH exit. Stderr never enters the decoder. A malformed, oversize, truncated or unsupported request fails the channel. Operation errors return an object with an `error` string. The server processes at most one request per invocation.

A complete hello request in hex is `01 00 00 00 0e 7b 22 6f 70 22 3a 22 68 65 6c 6c 6f 22 7d`. Numbers below are JSON integers unless specified.

| op | Additional request fields | Reply |
| --- | --- | --- |
| hello | none | protocol, OS, architecture, logical CPU availability, job slots, executable names found on PATH, feature names |
| hash | root, path | Lowercase SHA-256 hex |
| hashes | root, paths | Ordered hashes, maximum 16 input paths |
| start | id, root, sources, command, artifacts, optional parser and directory | running after detached worker creation |
| read | id, offset | state, base64 bytes, next byte offset, observed log size. Final results include exit code, elapsed seconds, truncation flag and bounded Rust/Java locations for reviewed source paths. |
| cancel | id | Observed state. A running reply acknowledges the request. Read again for the terminal state. |
| artifact | id, path, offset | Total size and base64 bytes. Offset zero also returns the full SHA-256. |

Job IDs are 32 hex characters generated before submission. A duplicate ID refuses a second launch. Following a lost reply, read the original ID before considering a new submission. SHA-256 pairs in the sources array identify the exact files to copy from the verified absolute workspace root. The SSH user's job directory retains private source copies and declared artifact names. Working-directory changes and referenced environment variables use the existing quoted POSIX profile invocation.

The server rejects absolute or traversal paths in relative fields and opens every component under the canonical root with no-follow semantics. Inputs and retrieved artifacts must be ordinary single-link files up to 8 MiB. Snapshots accept up to 10,000 entries or 128 MiB within the request frame limit. Commands are limited to 32 KiB. Two jobs can run concurrently, with up to 32 retained jobs per account. Admission is serialized, and each detached worker inherits a locked file description that its build command cannot inherit. A missing final result with a released job lease yields unknown. There is no replay of commands on reconnect.

The worker combines stdout and stderr, drains them independently of SSH, retains the first 8 MiB and marks truncated terminal output. Log and artifact reads return up to 24 KiB of decoded bytes per frame. A read at EOF returns an empty chunk. Cancellation targets the unreaped child's process group. Intentional daemonization into a new session is outside this job model. Reads of completed artifacts verify the declaration and current file type. The app compares the complete size and SHA-256 before presenting Files export.

The executable vectors in server/test.py exercise valid frames and boundary failures through independent OpenSSH sessions. The Swift/libssh2 client integration and unchanged transport regressions run through ios/SyncTests/test.sh.
