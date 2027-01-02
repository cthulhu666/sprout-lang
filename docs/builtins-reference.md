# Sprout Builtins Reference

Host-implemented runtime builtins and their effect annotations. Only a small
subset is the default implicit surface for ordinary modules; the rest sit behind
`stdlib.*` modules (`stdlib.terminal`, `stdlib.compiler`, `stdlib.bytes`, …).

For language semantics see [spec-v0.md](./spec-v0.md); for build/toolchain see
[development.md](./development.md).

For the `stdlib.*` modules that wrap these builtins see
[stdlib-reference.md](./stdlib-reference.md).

Runtime builtins (host-implemented):

Only a small subset is intended as the default implicit builtin surface.
Raw terminal control hooks and the neutral `analysis_*` snapshot hooks now sit
behind `stdlib.terminal` and `stdlib.compiler` for ordinary modules, even
though the underlying host builtins still exist.

Builtin effect convention:

- runtime-bound host interaction uses `!{IO}`
- pure host-backed computation stays pure
- `Maybe` / `Result` describe value-level failure or optionality, not
  effectfulness
- internal and compatibility hooks still follow the same typing rule, but they
  are not part of the preferred ordinary-module surface

### Where a builtin lives

Not every builtin is globally reachable. A builtin is declared either in
`stdlib/prelude.sprout` — which every program with a module header receives
automatically — or in the module that owns its surface, which must be imported
explicitly. The placement rule:

> An extern stays in the prelude if the prelude's own code calls it, if it is a
> hardcoded compiler intrinsic, or if it is language core (the `Ref` family, the
> char-indexed `String` operations, the `Vec`/`Dict`/`Set` primitives).
> Otherwise it moves to a module — but only to a **leaf** module, or one its
> consumers would import anyway.

**The leaf qualifier stopped being load-bearing on 2026-08-27.** It existed
because there was no cross-module dead-code elimination: `import stdlib.X` emitted
every definition in `X` and everything `X` imported, whether called or not. Homing
`env_get` in `stdlib.process` was measured at 247 extra lines of IR in a demo that
reads one variable, against 23 for a leaf `stdlib.env`. `dce.elim_unreachable` now
drops every declaration the entry point cannot reach, so an unused import
contributes nothing and neither figure reproduces. See
[spec-v0.md §3](spec-v0.md) — the qualifier is retained in the rule pending a
decision to remove it, which is a design change rather than a correction.

Note that an extern is invisible to the module system — the bundler never
registers extern names into a module's bindings, so a moved extern is still
called by **bare name**. Importing its module is what brings it into the build,
not the import list's contents. `export extern fn` decides whether other modules
may reach it; the prelude's externs follow that rule too (spec §"Externs are
outside the module system"). A consumer that forgets the import gets
`Unknown variable` from the typechecker or an undefined symbol at link time, not
a missing-import diagnostic.

`!{IO}` builtins in the prelude:

- `print(x: a) -> Unit !{IO}` (`where linear a, ToString a`) — Sprout, not a host builtin: it is
  `print_str(to_string(x))`. The externs are `print_str(s: String) -> Unit !{IO}` (stdout) and
  `eprint(val: String) -> Unit !{IO}` (stderr)
- `argv_get_bytes(index: Int) -> Maybe Bytes !{IO}` (`0` is the first user-supplied program argument; `Nothing` is an index past the last). The raw bytes, never checked: the OS does not promise UTF-8. `argv_all_bytes() -> List Bytes !{IO}` collects them. The String forms are `stdlib.argv`'s `get(index) -> Result Utf8Error (Maybe String)` and `all() -> Result Utf8Error (List String)`: `Err` for an argument that is not valid UTF-8, `Ok(Nothing)` for a missing one. Nothing in the runtime stops a program over a bad argument.

- `ref_new(val: a) -> Ref a !{IO}`, `ref_read(r: Ref a) -> a !{IO}`,
  `ref_write(r: Ref a, val: a) -> Unit !{IO}` — mutable references

Pure builtin in the prelude that nevertheless touches the terminal:

- `panic(msg: String) -> a` — writes `runtime error: <msg>` to stderr and exits 1,
  and is **deliberately not `!{IO}`**. An abort has no continuation, so nothing
  downstream can observe the write; the `a` return type already says it does not
  come back. Callable from a pure function, which is the point — an unreachable
  `| _ -> panic("… (internal error)")` arm does not make its function effectful.

  It is not alone in this, only the most visible: most pure builtins abort the
  same way on a precondition violation (`vector_length` and `vector_get` abort on
  a null vector), and they are pure too.
  Normative in spec §6; survey in `docs/effect-enforcement-v0.md` §6.

`!{IO}` builtins in modules — private to the declaring module unless it writes
`export extern fn` (spec §"Externs are outside the module system"); other modules
call the wrapper API:

| builtin | module | preferred call |
|---|---|---|
| `fs_*` (7: list_dir, stat_path, read_bytes, write_bytes, make_dir, remove, rename) | `stdlib.fs` | `fs.list_dir(…)`, `fs.stat(…)`, … ; `fs.read_text` / `fs.write_text` are Sprout over `fs_read_bytes` / `fs_write_bytes` (no String-valued file builtin exists) |
| `env_get_bytes(name) -> Maybe Bytes` | `stdlib.env` | `env.get(name)` — `Result Utf8Error (Maybe String)`: `Err` for a value that is not valid UTF-8, `Ok(Nothing)` for an unset name |
| `time_now_micros() -> Int` | `stdlib.time` | `time.now_micros()` — monotonic, for elapsed time |
| `wall_time_micros() -> Int` | `stdlib.time` | `time.wall_micros()` — realtime, for timestamps |
| `term_*` | `stdlib.terminal` | `terminal.write(…)`, `terminal.clear()`, … |
| `vec_make_filled`, `vector_mutset`, `vector_get_direct`, `vector_push`, `vector_truncate` | `stdlib.mutable` | the `MutVec` API; `vec_make_filled` is pure and also backs `LinVec` |
| `bytes_*` | `stdlib.bytes` | private; the `bytes.*` API (`bytes.length`, `bytes.get`, `bytes.slice`, `bytes.from_string`) |
| `crypto_*` | `stdlib.crypto` | private; the `crypto.*` API |
| `regex_*` | `stdlib.regex` | bare name for `regex_find_match`; the rest are private (`regex.*` API) |
| `proc_run_raw` | `stdlib.process` | `process.proc_run(…)`, `proc_run_with(…)` — `Result ProcError ProcResult`; see [process-run-v0.md](process-run-v0.md) |
- **Integer ranges have no builtins.** `IntRange` is an ordinary Sprout ADT declared in
  `stdlib/prelude.sprout` (`IntRange Int Int Int`), and `a..b` lowers to a call to the prelude's
  `range_up`. The five former builtins (`int_range`, `int_range_by`, `int_range_start`,
  `int_range_end`, `int_range_step`) and the `SPROUT_HEAP_RANGE` heap kind behind them were removed
  2026-08-19: the fields are three scalars, no operation on them needs the host, and the only place
  C constructed a range was `regex_find_range` misusing it as a two-Int transport. Listed here as a
  DELIBERATE absence — see `docs/ranges-v0.md` Appendix B, which argued for keeping them and is
  superseded there.
- **`tcp_*` visibility.** `tcp_listen`, `tcp_accept`, `tcp_write`, `tcp_connect`, `tcp_read_some`, `tcp_close` and `tcp_close_listener` are exported from `stdlib.net.raw`. `import stdlib.net` alone does not bring them into the build, but extern reach is per name across the build: once any module imports `stdlib.net.raw`, every module can call them. The other `tcp_*` externs below are private to `stdlib.net`.
- `tcp_listen(host: String, port: Int) -> Result stdlib.net.TcpError Int !{IO}` — binds and listens on an IPv4 literal. Port 0 lets the OS pick. A bad host or port is `Err TcpInvalidArgument`: a host name is rejected rather than resolved, and an IPv6 literal gets "IPv6 is not supported yet" (binding `::` needs an `IPV6_V6ONLY` choice, whose default differs by platform). Every socket-level failure is `Err TcpListenFailed "<step> <host>:<port>: <strerror>"`; only an `fcntl` failure still aborts.
- `tcp_listener_port(listener: Int) -> Int !{IO}` — the port a listener is bound to, via `getsockname`; the only way to learn the port the OS picked for port 0.
- `tcp_accept(listener: Int, park: Bool) -> Result stdlib.net.TcpError Int !{IO}` — **recoverable**, not fatal. With `park = true` (what `accept` passes) `EAGAIN` parks; `EINTR`, `ECONNABORTED` and the eight pending-network errnos [accept(2)](https://man7.org/linux/man-pages/man2/accept.2.html) says to *"treat like EAGAIN by retrying"* (`ENETDOWN`, `EPROTO`, `ENOPROTOOPT`, `EHOSTDOWN`, `ENONET`, `EHOSTUNREACH`, `EOPNOTSUPP`, `ENETUNREACH`) are retried inside the builtin, since none is an event a caller could act on. `EMFILE`/`ENFILE` and a full connection table shed, then park on the listener and retry inside the builtin, since no Sprout-visible primitive can wait for them; `park = true` never returns `TcpAcceptExhausted`. After `ACCEPT_FAIR_STREAK` calls in a row on one listener that did not park inside `tcp_accept`, the next call parks on the listener before its `accept()`, so other tasks run while connections keep arriving ([http-connection-cap-v0.md](http-connection-cap-v0.md), accept fairness). Everything else (`EBADF`, `EINVAL`, `ENOTSOCK`) becomes `Err TcpAcceptFailed`, which does not heal and should stop the loop. **`park = false`** (what `try_accept` passes) never parks: `EAGAIN` is `Err TcpWouldBlock`; `EMFILE`/`ENFILE` (after shedding up to 64 queued connections, while the reserve fd is armed) and a full connection table (after closing the one connection it accepted) are `Err TcpAcceptExhausted`, which the caller answers by closing idle connections and polling again. The retryable errnos still retry, and the fairness count is neither read nor changed.
- `tcp_write(conn: Int, payload: String) -> Unit !{IO}`
- `tcp_connect(host: String, port: Int) -> Result stdlib.net.TcpError Int !{IO}`
- `tcp_wait(conn: Int, interest: Int, ms: Int) -> Result stdlib.net.TcpError Int !{IO}` — **readiness only, moving no data.** Parks the calling task until the connection is ready for `interest` (1 = read, 2 = write, mirroring `SPROUT_POLL_READ`/`SPROUT_POLL_WRITE`) or `ms` elapses: `Ok(1)` = ready, `Ok(0)` = the deadline passed. `ms <= 0` reports "not ready" without parking, so a caller enforcing a *total* budget can pass the remaining slice and needs no special case once it is spent. Being interest-parameterised, this is the only park primitive read, write, connect and accept need.
- `tcp_read_some(conn: Int, max_bytes: Int) -> Result stdlib.net.TcpError Bytes !{IO}` — **transfer only, never parking.** One `recv` of at most `max_bytes` (clamped to 64 KiB): `Ok(chunk)` holds at least one byte, `Err TcpWouldBlock` means the kernel had none, `Err TcpEndOfStream` means the peer closed cleanly. Returns **Bytes**, not String: a socket carries arbitrary bytes and a Sprout String may not (see [spec-v0.md](./spec-v0.md) — always valid UTF-8, contains no NUL byte), so decoding is the caller's decision and goes through `bytes.to_string`, which returns a `Result`. Paired with `tcp_wait` by a loop in `stdlib.net`, which is where the timeout, size and rate policies now live.
- `tcp_write_some(conn: Int, payload: Bytes, offset: Int) -> Result stdlib.net.TcpError Int !{IO}` — the write-side twin: one `send` from `offset`, never parking. `Ok(n > 0)` on progress, `Err TcpWouldBlock` when the kernel took nothing, `Ok(0)` only for an already-exhausted payload. `offset` rather than a re-sliced tail is what keeps a Sprout-side write loop linear instead of O(n²) in the payload length.
- `tcp_read_exact(conn: Int, count: Int) -> Result stdlib.net.TcpError Bytes !{IO}` — parks until the connection is readable, then reads **one byte**; any `count` other than 1 is `Err TcpInvalidArgument`. It is `read_exact`'s no-deadline park (`tcp_wait` has no wait-forever mode), and `read_exact` itself is a Sprout loop over it and `tcp_read_some`. Scheduled for deletion once a wait-forever readiness primitive exists.
- `tcp_write_all(conn: Int, payload: Bytes) -> Result stdlib.net.TcpError Int !{IO}`
- `tcp_write_all_timeout(conn: Int, payload: Bytes, idle_ms: Int) -> Result stdlib.net.TcpError Int !{IO}` — `tcp_write_all` bounded by an **idle** deadline: no single stall may exceed `idle_ms`, and any byte the kernel accepts re-arms it, after which it returns `Err TcpTimeout` with the connection **still valid**. Idle rather than total follows nginx `send_timeout` ("the timeout is set only between two successive write operations, not for the transmission of the whole response"), so a slow-but-reading client is never cut off while one that stops reading entirely is. Without it, a client that requests a response larger than the socket buffers and then stops reading parks its handler in `send()` forever and never returns its connection handle — the write-side twin of the unbounded read. `idle_ms <= 0` attempts the write once without parking.
- `tcp_close(conn: Int) -> Unit !{IO}`
- `tcp_close_listener(listener: Int) -> Unit !{IO}`
- `http_request(method: String, url: String, headers: String, body: String, timeout_ms: Int, max_header_bytes: Int, max_body_bytes: Int) -> Result HttpError HttpResponse !{IO}` — `timeout_ms` is a **total** request deadline: one budget covering connect, send and the entire response read, reported as `Err HttpTimeout` when it runs out. Total rather than idle follows Go's `http.Client.Timeout` ("the timeout includes connection time, any redirects, and reading the response body") and reqwest's `timeout` ("applied from when the request starts connecting until the response body has finished") — the two established single-knob client APIs. Note the deliberate contrast with `tcp_write_all_timeout` above, which is an **idle** bound on nginx `send_timeout` prior art: that is a server-side per-operation primitive where cutting off a slow-but-reading peer is the failure to avoid, whereas this is a caller saying "give up after N ms". A consequence worth knowing: a peer that keeps dripping bytes cannot extend a request past its deadline, so streaming a large body needs a `timeout_ms` sized for the whole transfer. **The call parks rather than blocking** — sibling green tasks continue to run and timers continue to fire for its whole duration. That includes name resolution: `getaddrinfo` runs on a resolver thread while the task parks ([async-dns-v0.md](async-dns-v0.md)). A numeric host skips the lookup. Past 64 concurrent lookups, or if the request, pipe or thread cannot be created (an fd limit under load is the likely case), the lookup runs on the scheduler thread and blocks it for that one call. **`timeout_ms` does not bound the lookup**: the budget starts before it, but the call waits the lookup out and then spends whatever budget is left, so a slow resolver can hold a request well past its deadline. The `Host` line repeats the URL authority: `host:port` when the URL spells a port, else `host` (RFC 9112 §3.2). `stdlib.http_client` checks the URL and headers before this call ([stdlib-reference.md](stdlib-reference.md)); the line checks here are internal guards. A response with no header lines is valid, and a bare LF is accepted as a line terminator with a preceding CR ignored (RFC 9112 §2.2). The header block is returned as a valid UTF-8 String: a header line that is not valid UTF-8 is read as ISO-8859-1 (each byte 0x80-0xFF becomes U+0080-U+00FF), since RFC 9110 section 5.5 treats such bytes as opaque and older HTTP allowed ISO-8859-1; Python's `http.client` decodes headers the same way. The body is unaffected. **Response limits and framing**: the read is bounded by `max_header_bytes` (status line and headers, through the blank line) and `max_body_bytes` (raw bytes received after the head, so chunk framing counts); a limit below 1 aborts, as does `timeout_ms`, and `stdlib.http_client` turns each into `Err(HttpDecode ...)` first. A response to `HEAD` (the method string `"HEAD"`) or with status 204 or 304 has no body, and its `Content-Length`, `Content-Encoding` and `Transfer-Encoding` are not checked. Otherwise `Transfer-Encoding: chunked` wins over `Content-Length` (RFC 9112 §6.3). One head scan runs as bytes arrive, so a head past its limit, or a `Content-Length` past `max_body_bytes`, stops the read before the rest arrives; the socket is closed and every buffer freed on each path. The read also stops at `Content-Length` bytes and ignores extras. Results: `HttpTooLarge limit`; `HttpIncomplete` for EOF before `Content-Length` bytes, chunk data ending before the last chunk, or (TLS, Apple platforms) a close without the closure alert when the body is not framed; `HttpDecode` for an invalid or conflicting `Content-Length`, bad chunk syntax and a chunk size past `size_t`. A status of 400 or more is `HttpBadStatus` and its body is not read. **`https://` works only on Apple platforms**: elsewhere the call returns `Err (HttpNetwork "https unsupported on this platform")` before opening a socket.
- `crypto_random_bytes(count: Int) -> Result stdlib.crypto.CryptoError Bytes !{IO}`
- `term_clear() -> Unit !{IO}`
- `term_move(row: Int, col: Int) -> Unit !{IO}`
- `term_hide_cursor() -> Unit !{IO}`
- `term_show_cursor() -> Unit !{IO}`
- `term_read_key() -> String !{IO}` (reads one key from stdin; in TTY mode it reads immediately without waiting for newline). A NUL byte, or a malformed UTF-8 sequence, reads as U+FFFD. **Enters and leaves raw mode around each keypress**, which bounds what it can decode: it recognises `ESC [ A/B/C/D` and returns the tail bytes of anything longer — a modifier chord, an SGR mouse report, a bracketed paste — as separate fake keypresses. It also **blocks the OS thread**, so a key read starves every other green task. Use the session surface below for anything beyond a prompt; this one is kept for `stdlib.repl` and is unchanged.
- `term_read_line_bytes() -> Maybe Bytes !{IO}` (reads one stdin line, trims trailing `\n`/`\r\n`, returns `Nothing` at EOF; a NUL byte or bytes that are not UTF-8 are kept). `stdlib.terminal.term_read_line() -> Result Utf8Error (Maybe String) !{IO}` decodes it: `Ok(Nothing)` at EOF, `Err` for a line that is not valid UTF-8 or holds a NUL (the line is consumed).
- `stdin_read_bytes(n: Int) -> Maybe Bytes !{IO}` (reads exactly `n` bytes from stdin, NUL and non-UTF-8 bytes kept; `Nothing` when stdin ends first). All of stdin is `terminal.read_stdin_bytes()` / `terminal.read_stdin_text()`, built on `term_read_avail`; no path names stdin, so `fs.read_text("-")` reads a file called `-`
- `term_write(text: String) -> Unit !{IO}`
- `term_is_interactive() -> Bool !{IO}` — true when both stdin and stdout are terminals
- `term_raw_enter() -> Unit !{IO}` / `term_raw_exit() -> Unit !{IO}` — hold raw mode for a **session** rather than a keypress: no echo, no line buffering, and ctrl-C, ctrl-S and ctrl-Q delivered as ordinary bytes (`ISIG`/`IXON` off) so a UI can bind them. `OPOST` is off too, so `\n` no longer implies `\r` and `print` is unusable while raw mode is held — send diagnostics to stderr. `term_raw_enter` also installs a `SIGWINCH` handler and an `atexit` restore; the restore is mandatory rather than tidy, because a crash would otherwise strand the user's shell with echo off and no working ctrl-C. A no-op when stdin is not a terminal.
- `term_size() -> stdlib.terminal.TermSize !{IO}` — rows and columns from `TIOCGWINSZ`, falling back to `$LINES`/`$COLUMNS` and then 24x80, so a layout always has finite numbers. Nothing else can answer this: the DSR escape (`ESC[6n`) writes its reply into stdin, where `term_read_key` discards it.
- `term_read_avail(max: Int, ms: Int) -> stdlib.terminal.TermInput !{IO}` — up to `max` raw bytes, waiting at most `ms`. **Parks the calling task rather than the OS thread**, so timers, animation and network I/O keep running while a UI waits on the keyboard. `ms <= 0` polls once instead of waiting — it still returns `TermBytes` when input is already queued, and `TermIdle` only when there is none. `max` is capped at **4096** per call, so a large paste arrives over several calls. Returns `Bytes`, not `String`, because a read can land mid-UTF-8-sequence — decoding (CSI parsing, modifiers, mouse, paste, UTF-8 reassembly) belongs in Sprout, where it is testable. Three constraints worth knowing: **exactly one task may read stdin at a time** (a second one fails loudly, whether or not it parks, because both would otherwise race for the same bytes and the loser's read would block the thread); a resize is reported as `TermResized` on the *next* call rather than cutting a park short; and `TermEof` means end of input, which on a terminal held in raw mode a zero-byte read does **not** indicate (`VMIN=0` makes an empty queue read as zero), so an idle terminal answers `TermIdle`.

Application code should prefer the package surface in `stdlib.terminal`
(`write`, `hide_cursor`, `show_cursor`, `raw_enter`, `raw_exit`, `size`,
`read_avail`, `term_read_key_once`, and related helpers) instead of the raw
`term_*` hooks.

Snapshot analysis hooks — the REPL (`just repl`, which runs `sproutd`) and tooling reach the
compiler through these. They route to the self-hosted analysis service subprocess when
`SPROUT_ANALYSIS_SERVICE_CMD` is set. Each is a compiler-known builtin, not an `extern fn`
(`analysis_entries` in `stdlib/compiler/checker.sprout`), reachable through `stdlib.compiler`:

- `analysis_check_source(module_source: String) -> Result String Unit !{IO}`
- `analysis_declared_names_in_source(module_source: String) -> Result String (Vec String) !{IO}`
- `analysis_exported_names_in_source(module_source: String) -> Result String (Vec String) !{IO}`
- `analysis_symbol_inventory_in_source(module_source: String) -> Result String (Vec String, Vec String, Vec String) !{IO}` (`declared`, `imported`, `exported`)
- `analysis_symbol_locations_in_source(module_source: String) -> Result String (Vec (String, String, Int, Int)) !{IO}`
- `analysis_diagnostics_in_source(module_source: String) -> Vec (String, Int, Int) !{IO}`
- `analysis_type_of_in_source(module_source: String, expr: String) -> Result String String !{IO}`
- `analysis_eval_expr_in_source(module_source: String, expr: String) -> Result String (Vec String) !{IO}`
- `analysis_instances_in_source(module_source: String, query: String) -> Result String (String, Vec String) !{IO}`
- `analysis_complete_in_state(line_buffer: String, imports: Vec String, declarations: Vec String) -> (String, Vec String) !{IO}`

The stateful session externs are declared in `stdlib.compiler` and are private to it:

- `analysis_session_create(dummy: String) -> Int !{IO}`
- `analysis_session_update(session_id: Int, kind: String, line: String) -> Result String Unit !{IO}`
- `analysis_session_eval(session_id: Int, expr: String) -> Result String (Vec String) !{IO}`
- `analysis_session_type_of(session_id: Int, expr: String) -> Result String String !{IO}`
- `analysis_session_diagnostics(session_id: Int) -> Vec (String, Int, Int) !{IO}`
- `analysis_session_destroy(session_id: Int) -> Unit !{IO}`

- Evaluating a `Unit !{IO}` expression runs it and prints nothing more. Any other result, pure or
  from an `!{IO}` action, is printed through `ToString`, after what the action printed; a type with
  no instance is an error and nothing runs. A function or a polymorphic value is not run: the reply
  is its type, as `<fn: …>` or `<value: …>`.
- Every module can call these hooks without an import (`analysis_entries` in
  `stdlib/compiler/checker.sprout` is part of the builtin environment). `stdlib.compiler` is the
  supported wrapper; application code should use it.
- The self-hosted analysis service is served by `sproutd`: build it with
  `just build-sproutd` and run it with `sproutd --analysis-service <stdlib_root>`.
  (The former standalone `analysis_service_bin` / `just build-analysis-service`
  are retired — sproutd wraps the identical `analysis_service_driver.run_service`
  entry.) It implements `declared_names_in_source`, `exported_names_in_source`,
  `symbol_inventory_in_source`, `symbol_locations_in_source`, `check_source`,
  `diagnostics_in_source`, `type_of_in_source`, and `eval_expr_in_source` over a
  JSON-over-stdio protocol. Override the service command via
  `SPROUT_ANALYSIS_SERVICE_CMD`. The REPL starts it in its own process group, so a Ctrl-C at the
  terminal does not reach it; it stops when its stdin reaches EOF and removes its scratch dir.
  Every request it has read is answered, in order, so `sproutd --analysis-service <root> < requests`
  is a batch run. After EOF no child process (clang, the eval binary) starts and a running one is
  killed: an eval that has not finished gets an error reply ending in `input closed`, and requests
  that need no child process are answered as usual. `just analysis-cancel-smoke` checks this.
- The first eval needs the C runtime as object files. The service compiles them with clang and
  keeps them in `$XDG_CACHE_HOME/sprout/runtime-objs`, or `~/.cache/sprout/runtime-objs`, so later
  sessions skip that compile. An entry is keyed by the preprocessed `runtime/*.c` (so by every
  header they include, and the predefined macros), by `clang --version` and by the optimisation
  flag, and is checked against a digest before use. The service creates its cache dirs with mode
  0700, and does not use a cache dir that another user owns, or that group or others can write to;
  it says so on stderr and compiles. The 8 most recently used entries are kept. Without a usable
  cache dir the runtime is compiled once per session. The dir is safe to delete.

Native TCP listener and connection handle tables now reuse closed slots, so long-running native servers no longer fail after a fixed total number of accepted connections.

Pure value transforms and runtime-backed persistent data helpers:

- `int_to_string(value: Int) -> String` (runtime primitive; public formatting should prefer `to_string`)
- `char_to_string(value: Char) -> String` (traps on `Char` 0: a `String` holds no NUL)
- `char_from_codepoint(cp: Int) -> Char`
- `vector_from_list(xs: List a) -> Vector a` (the other `vector_*` externs are below)
- `double_to_string(x: Double) -> String` — the shortest of 15, 16 or 17 significant digits that reads
  back bit-equal, with `.0` appended to an integral value
- `to_double(n: Int) -> Double` — a compiler intrinsic (`sitofp`), no runtime symbol

Eleven string externs are **private to the prelude** and reachable from
`stdlib.*` modules only: `str_concat`, `str_len`, `str_slice`, `str_char_at`, `str_find`,
`str_compare`, `str_byte_len`, `str_slice_bytes`, `str_starts_with_at_byte`, `str_byte_at` and
`string_concat_many`. Application code uses `stdlib.string`, `++`, `compare` or `mconcat`, and
the diagnostic names which. Every other prelude extern is `export`ed.

- `str_concat(a: String, b: String) -> String`
- `str_len(s: String) -> Int`
- `str_slice(s: String, start: Int, count: Int) -> String` — O(start + count), not O(|s|) (total: a negative `start` counts as 0 and a negative `count` as an empty result)
- `str_char_at(s: String, index: Int) -> Maybe Char`
- `str_find(s: String, needle: String) -> Int` (`-1` when not found)
- `str_compare(left: String, right: String) -> Int` (`-1`, `0`, `1`)

The list above is the **char-indexed** core. The byte-indexed surface is declared in the
prelude too, because the prelude cannot import and `parse_int` and `parse_double` scan with it.
`stdlib.*` modules call it by bare name, not through a wrapper, because several sit in per-token
and per-byte parse loops. The whole-string splitters are not externs: `string.words` reads
with `str_byte_at` and `string.split` with `str_starts_with_at_byte`, both cutting with
`str_slice_bytes`. Moving `str_len` and `str_slice` onto `str_byte_at` is open (`BACKLOG.md`).

- `str_byte_len(s: String) -> Int` (O(1), from the CSTR header)
- `str_slice_bytes(s: String, byte_start: Int, byte_len: Int) -> String`

- `str_starts_with_at_byte(s: String, byte: Int, prefix: String) -> Bool`
- `str_byte_at(s: String, i: Int) -> Maybe Int` — O(1): byte `i` (0-255), or `Nothing` when `i` is
  out of range (negative or at least the byte length). A `match` on it builds no `Maybe`;
  `stdlib.string.byte_at_or` wraps that. See [string-byte-read-v0.md](./string-byte-read-v0.md)

Likewise `double_to_bits` / `double_from_bits` live in `stdlib.math`
(see [spec-v0.md §8.1.1](./spec-v0.md)), and the bitwise intrinsics live in
`stdlib.bits` (see [spec-v0.md §8.1.2](./spec-v0.md) and
[bitwise-int-ops-v0.md](./bitwise-int-ops-v0.md)). Both families are compiler
intrinsics with **no runtime symbol and no `APPROVED_BUILTINS` entry** — each
lowers to a machine instruction, so there is nothing to call:

- `bit_and(a: Int, b: Int) -> Int`, `bit_or`, `bit_xor` (same shape)
- `bit_not(a: Int) -> Int` — flips every bit, so `bit_not(0)` is `-1`
- `bit_shl(x: Int, n: Int) -> Int` — left shift; bits above position 63 are discarded
- `bit_shr(x: Int, n: Int) -> Int` — arithmetic (sign-filling) right shift
- `bit_shr_zf(x: Int, n: Int) -> Int` — logical (zero-fill) right shift

A shift count of `0..63` shifts as expected; `>= 64` saturates; a negative count
panics, and a negative *literal* count is a compile error.

`double_sqrt(x: Double) -> Double` is a third intrinsic, private to `stdlib.math` (`math.sqrt` is the
API): one `llvm.sqrt.f64`, no runtime symbol.

The `fs_*` externs are private to `stdlib.fs`:

- `fs_list_dir(path: String) -> Result FsError (List String) !{IO}`
- `fs_stat_path(path: String, follow: Int) -> Result FsError Entry !{IO}`
- `fs_read_bytes(path: String) -> Result FsError Bytes !{IO}`
- `fs_write_bytes(path: String, payload: Bytes) -> Result FsError Unit !{IO}`
- `fs_make_dir(path: String, mode: Int) -> Result FsError Unit !{IO}`
- `fs_remove(path: String) -> Result FsError Unit !{IO}`
- `fs_rename(from: String, to: String) -> Result FsError Unit !{IO}`

The scheduler externs park and resume green tasks, which Sprout cannot express. They are private
to `stdlib.task` (`task.*` is the API) except `task_yield`, which is exported:

- `__scope_open() -> Int !{IO}`, `__scope_join(scope_id: Int) -> Unit !{IO}`,
  `__scope_cancel(scope_id: Int) -> Unit !{IO}`
- `__scope_spawn(scope_id: Int, work: once Unit -> Unit !{IO}) -> Unit !{IO}`
- `__task_fork(scope_id: Int, work: once local Unit -> a !{IO}) -> Int !{IO}`,
  `__task_await(task_id: Int) -> a !{IO}`
- `__task_sleep(ms: Int) -> Unit !{IO}`
- `__await_deadline(scope_id: Int, task_id: Int, ms: Int) -> Bool !{IO}` — parks until the child
  finishes (`true`) or the deadline fires (`false`, child dropped)
- `__task_stop_reason() -> Int !{IO}` — `0` none, `1` cancelled, `2` timed out
- `task_yield() -> Unit !{IO}` — suspend the current task and run another ready one

The channel externs are private to `stdlib.chan`:

- `__chan_new(scope_id: Int, capacity: Int) -> Int !{IO}`, `__chan_close(chan_id: Int) -> Unit !{IO}`
- `__chan_send(chan_id: Int, value: a) -> Unit !{IO} where linear a`
- `__chan_recv(chan_id: Int) -> Recv a !{IO} where linear a`
- `__chan_select(chan_ids: List Int) -> Selected a !{IO} where linear a`

The `regex_*` externs are private to `stdlib.regex` except `regex_find_match`, which is exported
(see its section):

- `regex_validate(pattern: String) -> Result String Unit`
- `regex_is_match(pattern: String, text: String) -> Bool`
- `regex_find_match(pattern: String, text: String) -> Maybe Match`
- `regex_replace_all_literal(pattern: String, replacement: String, text: String) -> String`
- `regex_escape(raw: String) -> String`

The `bytes_*` externs below are private to `stdlib.bytes`. Application code uses `bytes.length`,
`bytes.get(index, value)`, `bytes.slice(start, count, value)` and `bytes.from_string`, which take
the value last.

- `bytes_length(value: Bytes) -> Int`
- `bytes_get(value: Bytes, index: Int) -> Maybe Int`
- `bytes_slice(value: Bytes, start: Int, count: Int) -> Bytes` (total: a negative `start` counts as 0 and a negative `count` gives an empty result)
- `bytes_append(left: Bytes, right: Bytes) -> Bytes`
- `bytes_singleton(value: Int) -> Bytes`
- `bytes_from_utf8(raw: String) -> Bytes`
- `bytes_to_utf8(value: Bytes) -> Result stdlib.bytes.Utf8Error String`
- `bytes_builder_bytes(value: Bytes) -> Builder`
- `bytes_builder_u16_be(value: Int) -> Builder`
- `bytes_builder_u32_be(value: Int) -> Builder`
- `bytes_builder_append(left: Builder, right: Builder) -> Builder`
- `bytes_builder_build(value: Builder) -> Bytes`
- `crypto_sha256(value: Bytes) -> Bytes`
- `crypto_hmac_sha256(key: Bytes, msg: Bytes) -> Bytes`
- `crypto_base64_encode(value: Bytes) -> String`
- `crypto_base64_decode(raw: String) -> Result stdlib.crypto.Base64Error Bytes`
- `crypto_bytes_xor(left: Bytes, right: Bytes) -> Result stdlib.crypto.BytesOpError Bytes`
- public JSON entrypoints live in `stdlib.json` as `parse(raw)` and `stringify(value)`; both return
  a `Result JsonError _`. `json_stringify(value: Json) -> String` is private to `stdlib.json` and
  reached only through `json.stringify`, which checks the tree first
- `vector_empty() -> Vector a`
- `vector_length(v: Vector a) -> Int`
- `vector_get(v: Vector a, index: Int) -> Maybe a`
- `vector_set(v: Vector a, index: Int, value: a) -> Vector a`
- `vector_append(v: Vector a, value: a) -> Vector a`
- `vector_concat(a: Vector x, b: Vector x) -> Vector x`

`stdlib.foreign` declares the raw-memory externs, all `!{IO}`. The loads
`unsafe_peek_u8`, `_u16`, `_u32`, `_i8`, `_i16`, `_i32`, `_i64` take `(off: Int, p: Ptr m a) -> Int`,
`unsafe_peek_f32` and `_f64` return `Double`, and `unsafe_peek_ptr` returns `Ptr Const b`. The stores
`unsafe_poke_8`, `_16`, `_32`, `_64` take `(off: Int, v: Int, p: Ptr Mut a) -> Unit`, `unsafe_poke_f32`
and `_f64` take a `Double`, and `unsafe_poke_ptr(off, q: Ptr k b, p)` stores a pointer.
`unsafe_copy(n: Int, src: Ptr m a, dst: Ptr Mut b) -> Unit` and
`unsafe_fill(n: Int, byte: Int, p: Ptr Mut a) -> Unit` move bytes. Private to the module:
`unsafe_lend_bytes(f: local Ptr m Unit -> c !{IO}, x: Bytes) -> c !{IO}` and
`bytes_alloc_zeroed(n: Int) -> Bytes !{IO}` (a fresh owner of `n` zeroed bytes per call; fails for
`n < 0`). See
[stdlib-reference.md](stdlib-reference.md) for what each does.

**`unsafe_pure`.** `stdlib.unsafe` declares a compiler intrinsic with no runtime symbol and no
`APPROVED_BUILTINS` entry (see [unsafe-primitives-v0.md](./unsafe-primitives-v0.md)):

- `unsafe_pure(action: local Unit -> a !{IO}) -> a where linear a` — runs `action(())` and gives
  its result a pure type. Private to `stdlib.unsafe`; reserved for the stdlib modules the compiler
  lists (`stdlib.linvec`). The argument must be a lambda literal, and the name cannot be a value.

Effect notes:

- Sprout v0 now tracks the built-in `IO` effect on function types.
- Pure functions omit an effect annotation.
- Effectful functions use `!{IO}`, for example `fn main() -> Unit !{IO} = ...`.
- Host-implemented builtins follow the same rule as user-defined functions:
  their declared type determines whether they are pure or `!{IO}`.
- Builtins that interact with runtime or external state use `!{IO}` even when
  they return `Maybe` or `Result`; pure value transforms stay pure even when
  they return `Maybe` or `Result`.
- Restricted effect polymorphism is supported for higher-order helpers via
  singleton effect variables such as:
  `fn apply_twice(f: Int -> Int !{e}, x: Int) -> Int !{e} = f(f(x))`.
- Executable `main` must stay concrete and have type `Unit !{IO}`.
- Effects do not change Sprout's strict execution order; they constrain which
  functions may call which other functions.
- An `effect` declaration adds a label beyond `IO` (spec §8.7;
  [effect-handlers-v0.md](effect-handlers-v0.md)). A signature may quantify at most one effect
  variable (spec §7 rule 9), and an open row `!{IO, e}` cannot be written there.

String/runtime helpers are host-implemented primitives. In the current experimental text slice, `str_len`, `str_slice`, `str_char_at`, and `str_find` use Unicode code-point semantics rather than UTF-8 byte offsets. Application code should use `stdlib.string`; the prelude's `str_*` externs are private to the prelude and `stdlib.*` modules, which the compiler enforces. The same applies to raw `regex_*` helpers, which are internal to `stdlib.regex`. The byte-offset builtins (`str_byte_len`, `str_slice_bytes`, `str_starts_with_at_byte`, `str_byte_at`) are prelude externs without `export`, so they are not reachable from an application either. The prelude declares them for its own scans: its number parsers read with `str_byte_at`.

Low-level runtime notes:

- `Vector` and `vector_*` builtins exist as backend/runtime primitives.
- `Vector` and the exported `vector_*` externs are reachable from any module: the prelude exports
  them, and nothing rejects their use outside `stdlib.*`. Application code uses `Vec`.
- `stdlib.collections` exports only `vec_singleton`; the collection surface is the prelude's.
- `Dict` and `Set` are prelude code (a weight-balanced tree), so there are no `map_*` builtins.
- Runtime failures follow one convention: `runtime error: <message>`, printed verbatim.
  A builtin's own message conventionally leads with its name (`vector_get: null vector`),
  but the runtime adds no label of its own — so a message must not embed the prefix itself.
- `sprout run` surfaces that as `error: runtime error: ...`.
- Native binaries print the same runtime-error message to stderr and exit with status `1`.

