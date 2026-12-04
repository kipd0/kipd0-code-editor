#ifndef WORKBENCH_SSH_H
#define WORKBENCH_SSH_H
#include <stddef.h>
#include <stdint.h>

typedef struct WSClient WSClient;
// One serial worker owns each client. Only ws_cancel may run concurrently.
WSClient *ws_new(void);
void ws_cancel(WSClient *);
void ws_free(WSClient *);
const char *ws_connect(WSClient *, const char *host, int port, uint8_t fingerprint[32]);
const char *ws_auth(WSClient *, const uint8_t pin[32], const char *user,
                    const char *password_or_key, int key_auth);
typedef void (*WSOutput)(void *, const uint8_t *, size_t, int stream);
typedef size_t (*WSInput)(void *, uint8_t *, size_t, int *cols, int *rows);
enum { WS_EXEC, WS_PTY_SHELL, WS_PTY_EXEC, WS_STDIO };
const char *ws_command(WSClient *, const char *command, int pty, int *status,
                       WSOutput, WSInput, void *);
const char *ws_command_wake(WSClient *, const char *, int, int *, WSOutput, WSInput, void *, int wake_fd);
// When read_ready returns zero, pause channel output until the next wakeup.
typedef int (*WSReadReady)(void *);
const char *ws_command_flow(WSClient *, const char *, int, int *, WSOutput, WSInput, void *, int wake_fd,
                            WSReadReady read_ready);
const char *ws_helper(WSClient *, const uint8_t *frame, size_t length, uint8_t *reply, size_t capacity, size_t *received);
typedef void (*WSPortReady)(void *, int);
const char *ws_forward(WSClient *, int remote_port, WSPortReady, void *);
int ws_valid_component(const char *name);
typedef int (*WSEntry)(void *, const char *, int directory);
enum { WS_LIST, WS_GET, WS_PUT, WS_MAX_FILE = 8 * 1024 * 1024 };
const char *ws_files(WSClient *, const char *root, const char *relative, int op,
                     const uint8_t *upload, size_t length, WSEntry, WSOutput, void *);
#endif
