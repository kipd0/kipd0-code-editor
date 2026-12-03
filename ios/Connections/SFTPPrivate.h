#ifndef WORKBENCH_SFTP_PRIVATE_H
#define WORKBENCH_SFTP_PRIVATE_H
#include "SSH.h"
#include <libssh2_sftp.h>

// Used only on the SSHJob worker after host verification and authentication.
LIBSSH2_SFTP *ws_open_sftp(WSClient *, uint8_t *fingerprint);
#endif
