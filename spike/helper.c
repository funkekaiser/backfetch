/*
 * Test stand-in for BackfetchHelper: sets the policy for iCloud-only ("dataless") files,
 * then runs restic as a child process and returns its exit code.
 *
 *   spike-helper none|off|on <restic arguments>
 *
 * It spawns and never execs, so a permission granted to this binary covers restic too.
 * For tests only: any program of the same user can use that permission through this helper. Remove
 * it from System Settings > Privacy & Security when you are done.
 */
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <errno.h>

extern char **environ;
static volatile sig_atomic_t child = 0;
static void forward(int sig) { if (child > 0) kill(child, sig); }

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: spike-helper none|off|on <restic arguments>\n"); return 64; }

    int policy = -1; /* none: leave whatever launchd or the parent set */
    if (!strcmp(argv[1], "on")) policy = IOPOL_MATERIALIZE_DATALESS_FILES_ON;
    else if (!strcmp(argv[1], "off")) policy = IOPOL_MATERIALIZE_DATALESS_FILES_OFF;
    else if (strcmp(argv[1], "none")) { fprintf(stderr, "bad policy\n"); return 64; }
    if (policy >= 0 && setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                                      IOPOL_SCOPE_PROCESS, policy) != 0) {
        perror("setiopolicy_np");
        return 70;
    }

    signal(SIGTERM, forward);
    signal(SIGINT, forward);
    argv[1] = RESTIC;
    pid_t pid;
    int rc = posix_spawn(&pid, RESTIC, NULL, NULL, argv + 1, environ);
    if (rc != 0) { fprintf(stderr, "cannot start restic: %s\n", strerror(rc)); return 71; }
    child = pid;

    int status;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR) { perror("waitpid"); return 71; }
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
