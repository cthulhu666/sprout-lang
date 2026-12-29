/* C side of the c_callback trap gate (scripts/c_callback_traps.sh): calls a callback, or calls it from
 * a thread the runtime did not start, ends a match the way the compiler does when no arm fits, and
 * supervises a child that holds a pseudo-terminal in raw mode (terminal_restore). */
#include <pthread.h>
#include <stdio.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

typedef long long (*cb_fn)(void);

long long call_cb(const void* cb) { return ((cb_fn)cb)(); }

/* A listener's thunk takes no argument here and returns nothing. */
void call_void(const void* fn) { ((void (*)(void))fn)(); }

static void* run_cb(void* cb) {
  ((cb_fn)cb)();
  return 0;
}

void call_from_thread(const void* cb) {
  pthread_t t;
  if (pthread_create(&t, 0, run_cb, (void*)cb) == 0) pthread_join(t, 0);
}

extern void sprout_abort_match(void);

void force_abort(void) { sprout_abort_match(); }

/* terminal_restore: forks. The child returns, with a fresh pseudo-terminal as its stdin; the parent
 * waits for it, then says whether the terminal's modes are as they were before the child touched them,
 * and exits with the child's status. The parent holds the slave open, so the modes outlive the child. */
void pty_supervise(void) {
  int master, slave;
  struct termios before, after;
  if (openpty(&master, &slave, 0, 0, 0) != 0 || tcgetattr(slave, &before) != 0) {
    fputs("pty_supervise: no pseudo-terminal\n", stderr);
    _exit(99);
  }
  pid_t pid = fork();
  if (pid < 0) _exit(99);
  if (pid == 0) {
    dup2(slave, 0);
    close(slave);
    close(master);
    return;
  }
  alarm(60);   /* a hung child fails the case instead of the gate */
  int status = 0;
  waitpid(pid, &status, 0);
  tcgetattr(slave, &after);
  int same = ((before.c_lflag ^ after.c_lflag) & (ICANON | ECHO | ISIG | IEXTEN)) == 0
          && ((before.c_iflag ^ after.c_iflag) & (IXON | ICRNL | BRKINT | INPCK | ISTRIP)) == 0
          && ((before.c_oflag ^ after.c_oflag) & OPOST) == 0;
  fputs(same ? "terminal restored\n" : "terminal left raw\n", stdout);
  fflush(stdout);
  _exit(WIFEXITED(status) ? WEXITSTATUS(status) : 98);
}

/* 1 when stdin is a terminal with canonical mode and echo off (what `raw_enter` makes it), else 0. */
long long tty_is_raw(void) {
  struct termios t;
  if (tcgetattr(0, &t) != 0) return 0;
  return (t.c_lflag & (ICANON | ECHO)) == 0;
}

/* closure slots (docs/c-closures-v0.md): a slot's pointer with a by-value struct parameter. */
typedef struct { long long a, b; } SlotPair;

long long call_pair_cb(const void* cb) { return ((long long (*)(SlotPair))cb)((SlotPair){1, 2}); }

typedef struct { long long a, b; } SlotPairResult;

long long call_mk_pair_cb(const void* cb) {
  SlotPairResult r = ((SlotPairResult (*)(long long))cb)(3);
  return r.a + r.b;
}
