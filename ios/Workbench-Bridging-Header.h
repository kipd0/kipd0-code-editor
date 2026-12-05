#include "Git/WorkbenchGit.h"
#include "Alpine/AcodeAlpine.h"

// The guest uname field is 65 bytes. Simulator and device hostnames can be longer.
static inline void workbench_set_guest_hostname(void) {
    extern const char *uname_hostname_override;
    uname_hostname_override = "alpine";
}
