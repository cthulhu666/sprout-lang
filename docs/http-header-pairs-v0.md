# All request headers (`header_pairs`) — v0

**Status:** landed. Experimental like all of `stdlib.http_server`, and not in `docs/spec-v0.md`.

## 1. Problem

A handler can read a header only by name (`request_header`). It cannot list them, because
`HttpRequest` is opaque. What is stored is also lossy: names are lowercased, and a repeated field
keeps only its last value, apart from the four names `fold_repeat` handles. The webhook inspector
(`docs/webhooks-v0.md`) has to show what was sent, so it could not be written without this.

## 2. Goals and non-goals

**Goal.** List every field line in the order received, with its name as sent.

**Non-goals.** Changing what `request_header` returns. An all-values lookup by name. Parsing comma
lists. Exposing what the parser rejects: a malformed header line is still a 400 before any handler
runs.

## 3. Prior art

Each row is from the named API's own page, read 2027-01-02.

| API | All headers | Repeats | Name case | One value of a repeat |
|---|---|---|---|---|
| Go `net/http` `Header` | `map[string][]string` | kept | canonicalised | first (`Get`) |
| Node `message.headers` | object | joined, or dropped for some names | lowercased | by name |
| Node `message.rawHeaders` | flat list, "exactly as they were received" | kept | kept | no lookup |
| Rust `http::HeaderMap` | multimap | kept | custom names lowercased | first (`get`) |
| ASGI `headers` | list of pairs | "must be preserved" | should be lowercase; kept on best effort | no lookup |

Maps are for lookup, lists are for fidelity. Node offers both, and so does this design. Order
between lines of the same name is significant (RFC 9110 §5.3).

## 4. Design

```sprout
# Every header line in the order received: the name as sent, the value trimmed.
export fn header_pairs(req: HttpRequest) -> Vec (String, String)
```

The name follows `query_pairs`, `form_pairs` and `cookie_pairs`.

**Representation.** `HttpRequestMeta` holds `Headers`: the `Dict`, and the decoded header block, a
`String` that `request_head` already builds. `header_pairs` cuts it on demand, as `query_pairs` cuts the target.
The `Dict` stays: framing and `request_header` use it. A line that is not a pair cannot be in a
stored block, because `parse_headers` has refused the request.

| option | cost on a request that never lists headers | verdict |
|---|---|---|
| export the `Dict` | none | repeats, order and case are already gone |
| replace the `Dict` with a list | none | each lookup scans a list whose length the peer picks |
| keep parsed pairs, name as sent | about two objects per header | no second parse, but every request pays |
| keep the split lines | the `Vec` and every line stay alive with the request | re-cuts anyway |
| **keep the block** | **16 bytes; one `String` stays alive** | **chosen** |

Listing is opt-in by being called. A middleware cannot be the switch: it runs after parsing, when the
list is gone unless the request kept it. A `ServerConfig` flag would make `header_pairs` return
something wrong when it is off.

Prototypes, `parse` on one request with 12 headers (2027-01-02, Linux x86_64, `-O2`). Allocations
are exact; the times are the best of 48 rounds on a busy machine, so a few µs are noise:

| | before | keep the block | keep pairs |
|---|---|---|---|
| objects | 343 | 343 | 369 |
| arena bytes | 18,832 | 18,848 | 19,776 |
| time | 156 µs | 156 µs | 153 µs |
| time, headers listed | n/a | 195 µs | 156 µs |

**No `request_header_all` here.** `query_param` is the first of `query_param_all`, but
`request_header` is the *last* of a repeat, and joined for `cookie` and `connection`. A matching name
would promise the wrong thing until that is settled. It stays in `BACKLOG.md`.

## 5. Tests and gates

`tests/stdlib/test_http_header_pairs.spr`: order, name case, repeats, an empty value, a value with
`:`, no headers, and two `cookie` lines that stay separate here. `test_http_header_cost.spr` gains a
`header_pairs` case, since the peer sizes the block. `bench/http_worker_pool` was not run (no `wrk` on
the machine); the cost claim rests on the `parse` measurements in §4.

The change touches `stdlib/`, so the seed gate applies, and the golden IR of the HTTP examples
changes. `just linux-smoke` is recommended for `http_server` edits.

## 6. Docs

`docs/stdlib-reference.md` lists `header_pairs`. An all-values lookup, and whether `request_header`
should return the first or the last of a repeat, stay open in `BACKLOG.md` ("All values of
one request header, by name").
