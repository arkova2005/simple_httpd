# Proposal: HTTP Caching System

## Why

Simple_httpd serves static files and dynamic pages but has no built-in HTTP response cache. Every request hits the handler — including repeated requests for the same uncacheable or unchanged resource — wasting CPU, I/O, and bandwidth. Dir.ml's ad-hoc conditional-response logic is incomplete (broken `If-Modified-Since`, missing `Last-Modified`, no `Vary`) and its `Age` calculation violates RFC 9111. A proper shared-cache layer reduces handler load, improves response times for repeat requests, and adds RFC-compliant validation so that 304 responses are correct and safe.

## What Changes

- **CacheControl** — New module for parsing, generating, and inspecting `Cache-Control` and `Expires` headers per RFC 9111 §5.2. Includes freshness-lifetime calculation (s-maxage, max-age, Expires−Date, heuristic) and storability rules.
- **ETag** — New module for ETag generation (strong/weak, MD5/SHA1/SHA256), parsing, strong/weak comparison, and conditional-request evaluation per RFC 9110 §13.2.2 (If-Match → If-Unmodified-Since → If-None-Match → If-Modified-Since).
- **ResponseCache** — New thread-safe in-memory cache using sharded `Atomic.t` storage with LRU eviction, TTL, Vary-based variant selection, tag-based group invalidation, and glob-pattern invalidation.
- **CacheFilter** — New Route.Filter that intercepts GET/HEAD requests, serves fresh entries without calling the handler (via `Route.Filter.Reply` early-response mechanism), revalidates stale entries, and caches handler responses on MISS. Includes stream-tap for caching dynamic chunkted responses up to a configurable limit, cookie/authorization bypass, and request `Cache-Control` honor.
- **Invalidating filter** — Companion filter for write routes (PUT, DELETE, POST) that invalidates the request URL and optional tags on 2xx/3xx.
- **Route.Filter.Reply exception** — New exception in Route.ml and handling in Server.ml for early response from a filter (short-circuits the handler entirely).
- **Dir.ml fixes** — Repair inverted `If-Modified-Since` comparison, add `Last-Modified`, fix 304 response to include `ETag`, `Cache-Control`, and `Vary`, remove incorrect `Age`.
- **X-Cache header** — Register `X-Cache` in the generated header enum for traceability (HIT/MISS/revalidate status).
- **Example and tests** — Caching example in `examples/caching.ml`, 48 unit/domain-safety/integration tests in `tests/cache_tests.ml`.

## Capabilities

### New Capabilities
- `http-cache/cache-control`: Parse, generate, and compute freshness/storability from `Cache-Control` and `Expires` headers.
- `http-cache/etag`: Generate, parse, compare, and evaluate conditional ETag headers (if-match, if-none-match, if-modified-since, if-unmodified-since).
- `http-cache/response-cache`: Thread-safe in-memory HTTP response store with sharded Atomic storage, LRU eviction, TTL, Vary matching, and tag/pattern/URL invalidation.
- `http-cache/cache-filter`: Route filter that serves cached GET/HEAD responses, revalidates stale entries, caches handler responses, and invalidates on writes.
- `http-cache/x-cache-header`: Non-standard `X-Cache` header for cache-hit/miss/revalidate traceability.

## Impact

- **New source modules**: `CacheControl.ml(i)`, `ETag.ml(i)`, `ResponseCache.ml(i)`, `CacheFilter.ml(i)` — all registered in `Simple_httpd.ml` and `Simple_httpd.mli`.
- **Modified core modules**: `Route.ml(i)` — added `Filter.Reply` exception; `Server.ml` — handle `Filter.Reply` for early response; `Dir.ml` — fix conditional logic and response headers; `gen/compile_headers_common.ml` — add `X-Cache`.
- **New dependencies**: None beyond `digestif` (already present for WebSocket SHA1).
- **New example**: `examples/caching.ml` with `examples/dune` entry.
- **New tests**: `tests/cache_tests.ml` (48 tests), `tests/cache_test.sh`, `tests/cache-test.expect`.
- **All builds and tests** run in WSL (Linux) only; Windows/native-OCaml builds are not supported.
