/* Regression test for pump_loop's roots reset (docs/c-callbacks-v0.md §3, "Unrelated hardening").
 *
 * pump_loop frees a finished fire-and-forget task's roots, and must switch the current roots back
 * to task 0 as well; before the fix `sprout_roots_current()` kept pointing at the freed roots. No
 * Sprout program can see that: the pointer is replaced at the next `sprout_roots_switch`. The one
 * place it is observable is the deadlock exit. Task 0 parks on a channel nobody sends to, the pump
 * runs the spawned task, frees it, finds nothing runnable and no IO, and calls `sprout_fail`,
 * whose `exit(1)` runs atexit handlers. The handler below is registered after the runtime's, so
 * it runs first, and checks the current roots are task 0's again.
 *
 * The process exits 1 by design, so the scenario runs in a forked child and the parent checks its
 * status and output.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include "../../runtime/sprout_scheduler.h"

long long __scope_open(void);
void      __scope_spawn(long long scope, long long work);
long long __chan_new(long long scope, long long capacity);
long long __chan_recv(long long chan);

/* Task body ABI: the handle points to an env whose slot 0 is the code pointer. */
static long long body(long long env, long long unit) { (void)env; (void)unit; return 0; }
static long long g_env[1] = {(long long)(uintptr_t)body};

static void observe_roots(void) {
  const char* msg = sprout_roots_current() == sprout_roots_main() ? "roots: task0\n"
                                                                 : "roots: DANGLING\n";
  if (write(STDOUT_FILENO, msg, strlen(msg)) < 0) _exit(2);
  if (msg[7] == 'D') _exit(2);
}

static void child(void) {
  atexit(observe_roots);   /* after the runtime's constructors registered theirs: runs first */
  long long scope = __scope_open();
  long long ch = __chan_new(scope, 0);
  __scope_spawn(scope, (long long)(uintptr_t)g_env);
  __chan_recv(ch);         /* parks task 0 forever: the pump deadlocks after the task is freed */
  _exit(3);                /* unreachable */
}

int main(void) {
  int fds[2];
  if (pipe(fds) != 0) { perror("pipe"); return 2; }
  fflush(NULL);
  pid_t pid = fork();
  if (pid < 0) { perror("fork"); return 2; }
  if (pid == 0) {
    close(fds[0]);
    dup2(fds[1], STDOUT_FILENO);
    dup2(fds[1], STDERR_FILENO);
    close(fds[1]);
    child();
  }
  close(fds[1]);
  char out[512];
  size_t n = 0;
  ssize_t r;
  while (n < sizeof(out) - 1 && (r = read(fds[0], out + n, sizeof(out) - 1 - n)) > 0) n += (size_t)r;
  out[n] = '\0';
  int status = 0;
  if (waitpid(pid, &status, 0) != pid) { perror("waitpid"); return 2; }
  if (WIFEXITED(status) && WEXITSTATUS(status) == 2) {   /* the observer's exit */
    fprintf(stderr, "FAIL: current roots not reset after the pump freed a task\n%s", out);
    return 1;
  }
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 1) {
    fprintf(stderr, "FAIL: child status %d, want exit 1 (the deadlock exit)\n%s", status, out);
    return 1;
  }
  if (strstr(out, "scheduler: deadlock") == NULL) {
    fprintf(stderr, "FAIL: child did not reach the deadlock exit\n%s", out);
    return 1;
  }
  if (strstr(out, "roots: task0") == NULL) {
    fprintf(stderr, "FAIL: current roots not reset after the pump freed a task\n%s", out);
    return 1;
  }
  printf("pump-roots-reset\n");
  return 0;
}
