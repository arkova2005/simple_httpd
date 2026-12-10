# Tasks: HTTP Caching System

> **Status**: All tasks are already implemented. This document serves as the implementation record.

## Task 1: Implement CacheControl module

**Files**: `src/CacheControl.ml`, `src/CacheControl.mli`

- [x] Define `t` record type with all Cache-Control directives
- [x] Implement `parse` with case-insensitive matching, quoted-value support, overflow handling, extensions preservation
- [x] Implement `to_string` with stable directive ordering
- [x] Implement `Expires` header parse/serialize (`of_headers`, `set_in`)
- [x] Implement `freshness_lifetime` per RFC 9111 §4.2.1
- [x] Implement `is_storable` for shared-cache storability check
- [x] Register module in `Simple_httpd.ml` and `Simple_httpd.mli`

## Task 2: Implement ETag module

**Files**: `src/ETag.ml`, `src/ETag.mli`

- [x] Define `t` type with `weak` and `value`
- [x] Implement `parse` and `parse_list` (`"*"` → `\`Any`)
- [x] Implement `to_string`
- [x] Implement `strong_equal` and `weak_equal`
- [x] Implement `of_string` content hasher with Md5/Sha1/Sha256 (via Digestif)
- [x] Implement `evaluate` for full conditional evaluation per RFC 9110 §13.2.2
- [x] Implement `if_none_match` header generation from ETag list
- [x] Register module in `Simple_httpd.ml` and `Simple_httpd.mli`

## Task 3: Implement ResponseCache module

**Files**: `src/ResponseCache.ml`, `src/ResponseCache.mli`

- [x] Define `key`, `entry`, `config` types
- [x] Implement sharded lock-free storage with `Atomic.t`
- [x] Implement `add` with size check, LRU eviction, Vary snapshot capture
- [x] Implement `find` with freshness check, Vary matching, `last_access` update
- [x] Implement `current_age` per RFC 9111 §4.2.3
- [x] Implement `invalidate_url`, `invalidate_pattern` (glob), `invalidate_tag`
- [x] Implement `purge_expired` and `clear`
- [x] Implement `stats`
- [x] Register module in `Simple_httpd.ml` and `Simple_httpd.mli`

## Task 4: Implement CacheFilter module

**Files**: `src/CacheFilter.ml`, `src/CacheFilter.mli`

- [x] Define `policy` type (`Auto | Bypass | Override`)
- [x] Implement `filter` with HIT (early response via `Filter.Reply`), stale revalidation, MISS
- [x] Implement request Cache-Control honor (`no-cache`, `no-store`) — `max-age=0`, `min-fresh`, `only-if-cached` are intentionally NOT implemented (see spec rationale)
- [x] Implement stream tap for cached chunked responses
- [x] Implement `invalidating` filter for write routes
- [x] Implement `X-Cache` header values for all cache outcomes
- [x] Register module in `Simple_httpd.ml` and `Simple_httpd.mli`

## Task 5: Add Route.Filter.Reply mechanism

**Files**: `src/Route.ml`, `src/Route.mli`

- [x] Add `exception Reply of Response.t`
- [x] Document in `Route.mli`

## Task 6: Handle Filter.Reply in Server.ml

**Files**: `src/Server.ml`

- [x] Catch `Route.Filter.Reply` in request-handling loop
- [x] Send the cached response via `Response.output_`
- [x] Log the cached response with `(cached)` tag

## Task 7: Fix Dir.ml conditional logic

**Files**: `src/Dir.ml`

- [x] Fix `If-Modified-Since` comparison (inverted logic)
- [x] Add `Last-Modified` header to Dir-produced responses
- [x] Fix 304 response: include `ETag`, `Cache-Control`, `Vary`
- [x] Remove incorrect `Age` header

## Task 8: Register X-Cache header

**Files**: `src/gen/compile_headers_common.ml`

- [x] Add `"X-Cache"` to extra-headers list with nonstandard flag
- [x] Rebuild: `dune build` (header becomes accessible as `Headers.X_Cache`)

## Task 9: Write tests

**Files**: `tests/cache_tests.ml`, `tests/cache_test.sh`, `tests/cache-test.expect`

- [x] CacheControl unit tests (parse empty, max-age, no-store, private, public, etc.)
- [x] ETag unit tests (parse, strong/weak, strong_equal, weak_equal, hasher, evaluate)
- [x] ResponseCache unit tests (store, find, miss, vary, glob invalidation, tag invalidation, purge, stats)
- [x] CacheFilter integration tests (HIT/MISS/stale/stream/bypass)
- [x] Domain safety test (N domains — concurrent store)
- [x] `cache_test.sh` shell integration test
- [x] Register tests in `tests/dune`

## Task 10: Write example

**Files**: `examples/caching.ml`, `examples/dune`

- [x] Create caching example demonstrating CacheFilter with a GET route and invalidating filter for writes
- [x] Register executable in `examples/dune`

## Task 11: Final verification

- [x] `dune build` succeeds
- [x] `dune runtest` succeeds (all 28 qtest + 48 cache tests pass)
- [x] All modules exported from `Simple_httpd.ml` and `Simple_httpd.mli`