# Webhook inspector (`webhooks/`) — v0

**Status:** landed. Not normative; `docs/spec-v0.md` governs the language.

## 1. What it is, and why it is in this repo

A small version of webhook.site: make a URL, send anything to it, see what arrived. It is a testbed
for `stdlib.http_server`: where the app hits a stdlib gap, the gap gets fixed upstream instead of
worked around (`repbit` follows the same rule). It starts here and moves to its own repository
later, so it is laid out like `ide/`: modules are `webhooks.*`, it imports `stdlib.*` and never the
reverse, and it has its own tests, recipes and `BACKLOG.md` section. It declares no `extern fn`.

## 2. Goals and non-goals for v0

**Goals.** Make a URL. Capture any method, sub-path, query, headers and body. List and inspect
requests, with new ones appearing without a manual reload. Set the response a URL gives.

**Non-goals.** Persistence, accounts, SSE, raw body download, e-mail, forwarding, scripting, and
deployment files.

## 3. Routes

A *bin* is one URL with its captured requests.

| route | does |
|---|---|
| `GET /` | home page with a "new URL" button |
| `POST /new` | makes a bin, 303 to its page; 503 when full (§4) |
| any method, `/<uuid>` and below | captures the request, answers with the bin's response |
| `GET /view/<uuid>` | the bin's requests, newest first |
| `GET /view/<uuid>/<seq>` | one request in full |
| `GET /view/<uuid>/latest` | `{"latest": <seq>}`, which the page polls |
| `GET`, `POST /view/<uuid>/response` | the response form; saving answers 303 back to it |

- The first path segment decides: a UUID is a capture, anything else is the app's. `Route` matches
  literal paths, so the app has its own small matcher until path params land (`BACKLOG.md` §2).
- The matcher also takes an absolute-form target (`GET http://host/<uuid>`).
- The app's routes take the methods listed, and `HEAD` where `GET` is; anything else is a 404.
- An unknown or dropped UUID answers 404, for a capture and for a view.
- A new bin answers `200`, `text/plain; charset=utf-8`, empty. `latest` is 0 until the first capture.
- The page polls every 2 seconds and reloads when the number changed. On a 404 it stops and says the
  URL is gone. The form is its own page, so a reload cannot wipe it.

## 4. State and limits

`webhooks.store` is pure: an immutable `Store` and functions over it, tested without sockets. The
handlers keep it in one `Ref`. A read-then-write is atomic because nothing parks between the two
(`docs/http-stateful-server-v0.md` §3).

A captured request holds its sequence number, wall-clock time, method, target, `header_pairs` and
body bytes. The page shows the body as text when it is UTF-8 and as hex when it is not. The list
cuts a method or target after 200 characters; the request's own page shows it whole.

| what | cap | at the cap |
|---|---|---|
| request body | 256 KiB (`max_body_bytes`) | 413 from the server, not captured |
| request headers | 64 KiB (the server default) | 431 from the server, not captured |
| response body | 64 KiB | the form refuses it |
| response content type | 256 bytes | the form refuses it |
| requests per bin | 100 | the oldest is dropped, and the page shows how many were |
| size per bin | 1 MiB | as above |
| bins | 100 | `POST /new` drops one abandoned bin (below); with none, it is a 503 |
| live connections | 64 | closed at once by the server |

**Abandoned** means idle for 10 minutes with nothing captured, or idle for 24 hours. The longest idle
of the first kind goes before any of the second. A capture, a view and a poll each count as activity,
so a bin someone is watching is never dropped. Nothing is dropped below the cap. Dropping the least
recently active bin regardless was rejected: 100 `POST /new` would then wipe everyone's captures.

**Size** counts the method, target, headers and body, and the bin's response content type and body,
plus a fixed charge per header line (96 B) and per request (384 B). Without the charge, a peer sending
thousands of tiny header lines would use far more memory than its bytes. Measured as live heap after a
full collection, with 100 bins filled by `store.capture`: a header line costs at most 88 B beyond its
bytes, a request about 260 B.

The newest request is kept even when it alone is over the cap: 64 KiB of `a:` lines is charged about
1.6 MB, so such a bin holds about 2 MB until the next capture.

## 5. Known limits

- **The URL is the only secret.** Whoever has a capture URL can build its `/view/` address and read
  what arrived. So the app never logs a target.
- **`POST /new` has no per-client limit.** 100 of them block new URLs for 10 minutes, and for 24 hours
  if each bin is also sent a request. Existing bins are not harmed. The app sees only the proxy's
  address, so a public deployment limits `POST /new` per client in the proxy (nginx `limit_req`).
- **The configured response is hostile content on the app's own origin.** With scripts allowed, one
  bin's page could install a service worker and read the address of every other bin. Every capture
  response therefore carries `content-security-policy: sandbox`, which runs no scripts and gives the
  page an opaque origin, and `x-content-type-options: nosniff`. A test pins both.
- **A browser cache would hide requests.** Chromium keeps a 410 that names no lifetime for good, so
  every capture response also carries `cache-control: no-store`.
- **A page full of `<` is slow to render**, and nothing else runs meanwhile. The list is cut for that
  reason; a request page is bounded only by the body and header caps (`BACKLOG.md` §2, `escape_html`).
- **Statuses** offered are the 2xx, 4xx and 5xx ones in `HttpStatus`. A 3xx would need a `Location`.
- **Response bodies** are text. The form posts a textarea, so a browser sends line ends as CRLF.
- **The URL shown for copying** takes its origin from the browser. Without JavaScript it is `http://`
  and the `Host` header, which is wrong behind a TLS proxy.
- **Requests the server refuses never reach the app**, so the page cannot show them: a chunked body
  (501), an oversized body or header block, a header that is not UTF-8, a duplicate `Host`, a
  conflicting `Content-Length`, a bare CR or LF, a timeout, and anything past the connection cap.
  For an inspector this is the most important gap to close.
- **The client address** is shown only as the proxy's header. The server binds loopback.

## 6. Layout, tests and gates

```
webhooks/main.sprout      wiring: port, templates, store, serve
webhooks/store.sprout     bins, captured requests, caps           (pure)
webhooks/api.sprout       matcher, handlers and template loading
webhooks/pages.sprout     view models for the templates           (pure)
webhooks/templates/       home, bin, request and response pages
tests/webhooks/           suites, run by `just test-webhooks`
scripts/webhooks_smoke.sh starts the server and drives it with curl
```

- **Suites:** which requests and bins are dropped and when, the size charge, the dropped count, the
  matcher, escaping of hostile headers and bodies, UTF-8 against hex, and the two security headers.
- **Smoke:** make a bin, send to it, read it back, change its response, and check that no target is
  logged. It binds port 0 and reads the port the server logs, because gates run in parallel.
- **Wiring:** `test-webhooks` joins `test` and gets its own `ci.yml` step. `webhooks-smoke` joins
  `gate` and the justfile's `GATES` list.
- **Docs:** `AGENTS.md` Directory Conventions, `README.md` and `docs/gates.md`.
- The template directory comes from `WEBHOOKS_TEMPLATES`, default `webhooks/templates`.
- Times use `log.format_iso8601`. Code-to-`HttpStatus` is a lookup over the offered statuses.

## 7. Order of work

1. ~~`header_pairs` (`docs/http-header-pairs-v0.md`), its own PR.~~ Landed.
2. ~~The app, as above.~~ Landed.
3. The stdlib gaps, each filed in `BACKLOG.md` §2 and each starting with a failing app test:
   - small: `Expect: 100-continue`; moving `format_iso8601` to `stdlib.time`;
   - medium: `Bytes` response bodies; showing refused requests;
   - needs its own design: request streaming with chunked bodies; streamed responses for SSE; status
     codes outside `HttpStatus`, which is closed on purpose.
4. Persistence, then extraction (`BACKLOG.md` §4.6).
