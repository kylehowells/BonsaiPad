// SPDX-License-Identifier: GPL-3.0-or-later
// Small embedding boundary for the pinned LinuxRunner/iSH interpreter.
#define ISH_INTERNAL
#include "BonsaiLinux.h"
#include <poll.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/stat.h>
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/calls.h"
#include "kernel/signal.h"
#include "fs/fake.h"
#include "fs/real.h"
#include "fs/fd.h"
#include "fs/path.h"
#include "fs/devices.h"
#include "fs/dev.h"
#include "tools/fakefs.h"

static int input = -1, output = -1;
static atomic_bool alive;
static atomic_bool cancelled;
static bool bootAttempted;
static char importError[1024];

int BP_LinuxImport(const char *archive, const char *root) {
    struct fakefsify_error error = {0};
    bool ok = fakefs_import(archive, root, &error, (struct progress){});
    snprintf(importError, sizeof(importError), "line %d, code %d: %s", error.line, error.code, error.message ? error.message : "unknown error");
    free(error.message);
    return ok ? 0 : -1;
}
const char *BP_LinuxImportError(void) { return importError; }

static struct fd *host_fd(int value) {
    struct fd *fd = adhoc_fd_create(&realfs_fdops);
    fd->real_fd = value;
    fd->dir = NULL;
    struct stat info;
    if (fstat(value, &info) == 0) {
        fd->stat.mode = info.st_mode;
        fd->stat.inode = info.st_ino;
    }
    return fd;
}

static void guest_exit(struct task *task, int status) {
    if (task->pid != 1) return;
    atomic_store(&alive, false);
    // Never let an embedded guest's shutdown terminate the iPad application.
    // The runtime is unavailable until the app restarts if PID 1 dies.
    pthread_exit(NULL);
}

int BP_LinuxBoot(const char *root, const char *workspace) {
    if (atomic_load(&alive)) return 0;
    if (bootAttempted) return -1;
    bootAttempted = true;
    char data[4096];
    snprintf(data, sizeof(data), "%s/data", root);
    int err = mount_root(&fakefs, data);
    if (err < 0) return err;
    if ((err = become_first_process()) < 0) return err;
    current->thread = pthread_self();
    do_mount(&procfs, "proc", "/proc", "", 0);
    do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);
    prepare_guest_runtime_dirs();
    generic_mknodat(AT_PWD, "/dev/null", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_NULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/zero", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_ZERO_MINOR));
    generic_mknodat(AT_PWD, "/dev/urandom", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_URANDOM_MINOR));
    if ((err = fakefs_bind_mount("/workspace", workspace, false)) < 0) return err;
    struct fd *cwd = generic_open("/workspace", O_RDONLY_, 0);
    if (IS_ERR(cwd)) return (int)PTR_ERR(cwd);
    fs_chdir(current->fs, cwd);
    int in[2], out[2];
    if (pipe(in) || pipe(out)) return -1;
    input = in[1]; output = out[0];
    current->files->files[0] = host_fd(in[0]);
    current->files->files[1] = host_fd(out[1]);
    current->files->files[2] = fd_retain(current->files->files[1]);
    const char args[] = "/bin/sh\0";
    const char env[] = "HOME=/root\0PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\0TERM=dumb\0PYTHONMALLOC=malloc\0PYTHONDONTWRITEBYTECODE=1\0GODEBUG=asyncpreemptoff=1\0GOMAXPROCS=2\0";
    if ((err = do_execve("/bin/sh", 1, args, env)) < 0) return err;
    exit_hook = guest_exit;
    atomic_store(&alive, true);
    err = task_start(current);
    if (err < 0) {
        atomic_store(&alive, false);
        task_discard_unstarted(current);
    }
    current = NULL;
    return err;
}

char *BP_LinuxRun(const char *command, int timeoutSeconds) {
    if (!atomic_load(&alive)) return strdup("Linux runtime is unavailable; restart the app.\n[exit 1]");
    // Quote the complete command as one shell argument. A fresh session allows
    // timeout cancellation to kill its descendants while preserving PID 1.
    size_t n = strlen(command), cap = n * 4 + 1024;
    char *script = calloc(1, cap);
    strcpy(script, "setsid /bin/sh -c '");
    size_t p = strlen(script);
    for (size_t i = 0; i < n; i++) {
        if (command[i] == '\'') { memcpy(script + p, "'\\''", 4); p += 4; }
        else script[p++] = command[i];
    }
    strcpy(script + p, "' < /dev/null &\nbp_pid=$!\nprintf '\\036BP_PID:%s\\037' \"$bp_pid\"\nwait \"$bp_pid\"\nbp_status=$?\nprintf '\\036BP_DONE:%s\\037' \"$bp_status\"\n");
    size_t length = strlen(script), sent = 0;
    while (sent < length) {
        ssize_t count = write(input, script + sent, length - sent);
        if (count <= 0) { free(script); return strdup("Linux input closed.\n[exit 1]"); }
        sent += count;
    }
    free(script);
    // Drain even after the display limit so a verbose process cannot deadlock.
    char *result = calloc(1, 65537);
    size_t used = 0;
    char pending[8193] = {0}; size_t pendingLength = 0;
    int pid = 0, status = 1;
    bool timedOut = false, finished = false, wasCancelled = false;
    time_t deadline = time(NULL) + timeoutSeconds;
    while (atomic_load(&alive)) {
        struct pollfd fd = {.fd = output, .events = POLLIN};
        if (poll(&fd, 1, 100) > 0) {
            char buffer[4096]; ssize_t count = read(output, buffer, sizeof(buffer));
            if (count <= 0) break;
            for (ssize_t i = 0; i < count; i++) {
                char ch = buffer[i];
                if (pendingLength || ch == '\036') {
                    if (pendingLength < sizeof(pending)-1) pending[pendingLength++] = ch;
                    if (ch == '\037') {
                        pending[pendingLength] = 0;
                        if (!strncmp(pending, "\036BP_PID:", 8)) pid = atoi(pending + 8);
                        else if (!strncmp(pending, "\036BP_DONE:", 9)) { status = atoi(pending + 9); finished = true; }
                        pendingLength = 0;
                    } else if (pendingLength == sizeof(pending)-1) pendingLength = 0;
                } else if (used < 64000) result[used++] = ch;
            }
            if (finished) break;
        }
        if (!timedOut && (time(NULL) >= deadline || atomic_load(&cancelled))) {
            timedOut = true;
            wasCancelled = atomic_load(&cancelled);
            if (pid > 1) send_group_signal(pid, SIGKILL_, SIGINFO_NIL);
            deadline = time(NULL) + 5;
        } else if (timedOut && time(NULL) >= deadline) {
            // Do not let subsequent commands share an unsynchronized stream.
            atomic_store(&alive, false);
            break;
        }
    }
    atomic_store(&cancelled, false);
    if (!finished) atomic_store(&alive, false);
    snprintf(result + used, 1536, "%s\n[exit %d]", wasCancelled ? "\nLinux command cancelled." : timedOut ? "\nLinux command timed out." : "", status);
    return result;
}

void BP_LinuxFree(char *value) { free(value); }
void BP_LinuxCancel(void) { atomic_store(&cancelled, true); }
