// Link-time checks for the Linux integration executable, which owns one RustAnalysis.
#include "../Connections/SSH.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

WSClient *__real_ws_new(void);
void __real_ws_free(WSClient *);

static atomic_int live_clients;

static void require_idle(void) {
    if (atomic_load(&live_clients) != 0) {
        fputs("Analyzer exited before SSH client cleanup finished.\n", stderr);
        abort();
    }
}

WSClient *__wrap_ws_new(void) {
    WSClient *client = __real_ws_new();
    if (client) {
        if (atomic_fetch_add(&live_clients, 1) != 0) {
            fputs("Replacement analyzer overlapped the previous SSH client.\n", stderr);
            abort();
        }
        if (atexit(require_idle) != 0) abort();
    }
    return client;
}

void __wrap_ws_free(WSClient *client) {
    __real_ws_free(client);
    atomic_fetch_sub(&live_clients, 1);
}
