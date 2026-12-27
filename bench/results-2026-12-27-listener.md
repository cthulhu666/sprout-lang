# C listeners: post, latency and drain loops - 2026-12-27

`bench/c_listener/bench.sh 7`, on stage 2B of [c-listeners-v0.md](../docs/c-listeners-v0.md) (#926).
The measurements §8 asks for: what a foreign thread pays to post, how long a call takes from the post
to `f` running on the runtime thread, and how many calls a `wait` loop and a `poll` loop run.

Machine: Apple M3 Pro, Homebrew clang 23.1.8, target `arm64-apple-darwin24.6.0`, linked at `-O2`.
Load average 8.6 at the start of the run (other sessions were using the machine). Seven runs per
path, the median of the per-run numbers. `f` is an empty function (`post`), records its latency
(`latency_*`) or acks (`wait`, `poll`).

| measurement | value |
|---|---:|
| post from a foreign thread, ns per call (10^6 posts per run) | 5.55 |
| latency post to f, runtime thread idle in `wait`, p50 | 15 us |
| latency post to f, runtime thread idle in `wait`, p99 | 136 us |
| latency post to f, runtime thread busy (50 us slices, `poll` between), p50 | 27 us |
| latency post to f, runtime thread busy, p99 | 75 us |
| calls per second, `wait` loop (bursts of 100, 2 x 10^6 calls per run) | 17.5 x 10^6 |
| calls per second, `poll` loop (same bursts) | 10.7 x 10^6 |

## Reading

- **Post.** One call from a foreign thread costs about 5.6 ns when nothing else touches the queue:
  an uncontended mutex lock and unlock, the copy of the words into the ring, and one `write(2)` of
  the wake byte for the first call into an empty ring (a 10^6-call run pays it once). It allocates
  nothing and makes no GC call. With the runtime thread draining at the same time the producer also
  waits for the mutex, which the throughput rows include.
- **Latency, idle.** The runtime thread is parked in `wait`; the post writes the byte, the poller
  wakes the task and `f` runs. The p99 (136 us) is nine times the p50; the run does not split it
  between the wake of the sleeping runtime thread and the loaded machine.
- **Latency, busy.** The runtime thread runs 50 us slices and polls between them, so a call waits up
  to one slice plus the poll: p50 is about half a slice (27 us of 50), p99 is above a whole slice
  (75 us, on a loaded machine). It does not park, so the poller wake is not in the number. A program that never polls would not see
  the call: this is the cost of the design's choice that the program, not a hidden task, runs `f`.
- **Throughput.** The producer posts 100 calls, then waits until all are run, so each loop pays its
  entry cost once per burst. The `poll` loop re-enters at once and takes the mutex the producer needs
  for each post; the `wait` loop parks until the byte arrives and then runs the whole burst, so the
  producer rarely meets the consumer on the lock. That is the likely cause of the gap and it was not
  separated from the dispatch cost here. A `poll` loop is the entry for a thread that must not park
  (a frame loop), a `wait` loop for one that can.
