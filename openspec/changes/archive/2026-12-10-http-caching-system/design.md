# Design: HTTP Caching System

## Overview

Four new modules and minimal modifications to existing core modules implement a shared-cache layer for Simple_httpd. The design is lock-free (using OCaml 5 `Atomic.t`), uses a sharded in-memory store with LRU eviction, and integrates via a `Route.Filter.t` that can short-circuit the handler via `Route.Filter.Reply`.

## Architecture

```
Client Request
       │
       ▼
  Server.ml ──► Route matching
       │
       ▼
  CacheFilter (on GET/HEAD)
       │
       ├── HIT (fresh) ──► Route.Filter.Reply ──► Server.ml sends response
       │
       ├── STALE ──► revalidation request ──► handler
       │                  │
       │                  ├── 304 ──► update cache ──► return cached body
       │                  └── 200 ──► cache new response ──► return
       │
       └── MISS ──► handler
                       │
                       ├── cacheable ──► ResponseCache.add ──► return
                       └── uncacheable ──► return (not stored)
```

## Module Dependencies

```
CacheFilter
    ├── ResponseCache
    │     ├── CacheControl (freshness, storability)
    │     └── ETag (revalidation headers)
    ├── Route.Filter.Reply (exception)
    └── Headers (X-Cache, Vary)
```

## Component Design

### 1. CacheControl (`CacheControl.ml/mli`)

**Data structure**: A record with option fields for numeric directives and boolean fields for flag directives, plus an extensions list.

**Parsing strategy**: Split on `,`, trim each directive, split on `=` to get key/value. Key is lowercased and matched against known directive names. Numbers are parsed with `int_of_string_opt` and validated against overflow (absolute value > max_int/2). Field lists (`no-cache="Set-Cookie"`) are stored as extensions.

**Freshness lifetime** (RFC 9111 §4.2.1):
1. `s-maxage` if shared cache → `max-age` if present → `Expires - Date` if both present → `None`.
2. Negative `Expires - Date` result treated as absent (immediately stale).

**Storability check**: `no-store` blocks all caches; `private` blocks shared caches; 206 blocked; else allowed when explicit freshness exists.

### 2. ETag (`ETag.ml/mli`)

**Data structure**: `{ weak: bool; value: string }`.

**Content hasher**: Uses `Digestif` (Md5, Sha1, Sha256) — already in dependency chain for WebSocket. Produces hex-encoded tag values prefixed with hash type and path.

**Conditional evaluation** (RFC 9110 §13.2.2): A single `evaluate` function takes current ETag, last_modified, and all four conditional headers. Returns `\`Ok` (proceed) or `\`NotModified` (304) or `\`PreconditionFailed` (412). Evaluation order:
1. If-Match (strong) → fail 412
2. If-Unmodified-Since → fail 412
3. If-None-Match → 304
4. If-Modified-Since → 304

### 3. ResponseCache (`ResponseCache.ml/mli`)

**Sharding**: `n` independent shards (default 16). Each shard contains:
- `table : (key, entry) Hashtbl.t` — stored in an `Atomic.t` along with shard-level stats.
- Operations on each shard are performed by reading the atomic, creating a new immutable hashtbl copy with the change, and CAS-swapping the atomic.

**Lock-freedom rationale**: OCaml 5 Atomic.t provides a sequentially-consistent store instruction. Since `Hashtbl.copy` is O(n) per operation, shards limit the per-operation cost. For 16 shards and 8192 max entries, each shard holds ~512 entries; copy is negligible.

**LRU eviction**: On insert when the shard is at capacity (`max_bytes` or `max_entries`), scan the shard's entries to find the one with the smallest `last_access` value, remove it, repeat until under limit. Each entry tracks `last_access` as an `Atomic.t float` updated on hit (no CAS — a racy stale value is acceptable for LRU ordering).

**Vary matching**: On lookup, check the request headers against the stored `vary` snapshot. Full mismatch → miss. The snapshot is taken at store time from the request headers named in the response's `Vary` header.

**Glob pattern matching**: A simple `glob_match` function supports `*` (any chars within a path segment) and `**` (any path segments). Used for `invalidate_pattern`.

### 4. CacheFilter (`CacheFilter.ml/mli`)

**Filter type**: Implements `Route.Filter.t` which provides a `filter` function receiving `(req, resp)` and returning unit or raising.

**Cache flow** (GET/HEAD):
1. Normalize request — extract `host` (from `Host` header) and `path`.
2. Determine policy (`Auto`, `Bypass`, or `Override`).
3. Check `honor_request_cc` for `no-store` → bypass, `no-cache` → skip fresh lookup.
4. `ResponseCache.find` → HIT → raise `Route.Filter.Reply` with cached response.
5. Stale → revalidate (set INM/IMS headers on request, call handler).
6. MISS → call handler, then maybe store.

**Stream tap**: Wraps `Response.t` body output function with a buffering layer. If the total body written stays within `cache_streams_up_to` bytes, the buffer is used as the cache body.

**Invalidating filter**: A separate `Route.Filter.t` that calls the handler first, then invalidates URL and tags from `X-Cache-Tags` response header on 2xx/3xx.

### 5. Route.Filter.Reply

**Mechanism**: An exception defined as `exception Reply of Response.t` in `Route.ml`, caught in `Server.ml`'s request-handling loop. The filter raises it to return a response without calling the handler.

### 6. Server.ml Changes

Add a handler around the filter->handler call:
```
try
  handler oc req ~resp
with
| Route.Filter.Reply r -> send_response oc r
```

### 7. Dir.ml Changes

1. **If-Modified-Since**: Fix inverted comparison — ensure `if_modified_since >= last_modified` produces 304, not the reverse.
2. **Last-Modified**: Add `Last-Modified` header to Dir.ml responses (was missing).
3. **304 response**: Include `ETag`, `Cache-Control`, and `Vary` in 304 per RFC 9110 §15.4.5.
4. **Age**: Remove incorrect `Age` header calculation (was not RFC-compliant).

### 8. X-Cache Header Registration

In `gen/compile_headers_common.ml`, add a `"X-Cache"` entry to the extra-headers list with nonstandard flag. The code generator produces `Headers.X_Cache`.

## Configurability

`CacheFilter.filter` exposes parameters:
- `?cache` — ResponseCache instance (default: create one with default config).
- `?policy` — per-request policy function.
- `?rules` — per-path prefix policy rules.
- `?ignore_cookies` — default `false` (Set-Cookie blocks caching).
- `?honor_request_cc` — default `true`.
- `?cache_streams_up_to` — default `0` (disabled).

`ResponseCache.create` takes config:
- `?config` — override `max_bytes`, `max_entries`, `max_entry_bytes`, `shards`.
- `?now` — clock function (for tests).

## Example Usage

```ocaml
let cache = ResponseCache.create () in
Server.add_route_handler
  ~filter:(CacheFilter.filter ~cache ())
  route handler
```

For invalidating writes:
```ocaml
Server.add_route_handler
  ~filter:(CacheFilter.invalidating ~cache)
  route handler
```

## Platform Constraints

All modules use Linux-specific APIs (epoll in the server, TCP_CORK). The cache modules themselves are pure OCaml with no platform dependencies, but they are tested only under Linux/WSL.

## Security & Privacy Considerations

1. **Private responses**: `private` Cache-Control directive prevents shared-cache storage.
2. **Authorization**: Requests with `Authorization` header bypass the cache unless response has `Cache-Control: public`.
3. **Set-Cookie**: Responses with `Set-Cookie` are not cached by default.
4. **Vary: ***: Prevents storage entirely (wildcard Vary is unsafe for shared caches).
5. **Request no-store**: Client can opt out of caching for individual requests.
6. **Tag invalidation**: Tags allow targeted invalidation by application logic (not user-controlled).