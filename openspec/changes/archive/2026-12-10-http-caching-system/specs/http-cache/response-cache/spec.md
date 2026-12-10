# In-Memory Response Cache

## Scope

Thread-safe in-memory storage of HTTP response entries with TTL, LRU eviction, Vary-based variant selection, and tag-based/pattern-based invalidation for a shared-cache subsystem.

## Functional Requirements

### FR-RC-1: Data Model

A cache entry MUST store:

| Field | Type | Description |
|---|---|---|
| `code` | `Response_code.t` | HTTP status code |
| `headers` | `Headers.t` | Response headers (hop-by-hop, Set-Cookie, Age, Content-Length excluded) |
| `body` | `string` | Response body (immutable, safe to share across domains) |
| `stored_at` | `float` | Unix epoch time when entry was stored |
| `initial_age` | `float` | Age of the response at storage time (from Age header or Date header estimate) |
| `etag` | `ETag.t option` | ETag of the stored response |
| `last_modified` | `float option` | Last-Modified timestamp |
| `cc` | `CacheControl.t` | Parsed Cache-Control of the stored response |
| `vary` | `(Headers.header * string) list` | Snapshot of request header values for Vary matching |
| `tags` | `string list` | Invariant tags attached by the application |
| `size` | `int` | Total byte size of the entry (`headers + body + overhead`) |
| `last_access` | `Atomic.t float` | Timestamp of last hit (used for LRU; updated with `Atomic.set`, no CAS needed) |

### FR-RC-2: Cache Key

A cache key MUST be `{ host : string; path : string }` where:

1. `path` is the URL-decoded path with query parameters sorted alphabetically by key.
2. The host and path together uniquely identify a cached resource (within the cache scope—the caller is responsible for using a cache instance per origin server or `Host` scope).

### FR-RC-3: Configuration

The cache MUST be configurable with:

| Parameter | Default | Description |
|---|---|---|
| `max_bytes` | 64 MiB | Total byte limit across entries |
| `max_entries` | 8192 | Maximum number of entries |
| `max_entry_bytes` | 4 MiB | Maximum body size for a single entry |
| `shards` | 16 | Number of internal shards for lock-free concurrency |
| `now` | `Unix.gettimeofday` | Clock function (configurable for tests) |
| `shared` | `true` | Whether the cache is a shared cache (respects `private`, uses `s-maxage`) |

### FR-RC-4: Store (Add)

1. The cache MUST accept a response for storage with its key, parsed `CacheControl`, and optional tags.
2. An entry MUST NOT be stored if the response body size exceeds `max_entry_bytes`.
3. An entry MUST NOT be stored if the response status is not cacheable (not in 200, 203, 301, 308, 404, 410 — configurable via `CacheFilter`).
4. An entry MUST NOT be stored if `Cache-Control: no-store` is present.
5. An entry MUST NOT be stored if `Cache-Control: private` and the cache is shared.
6. The `vary` snapshot MUST capture the request header values specified by the response `Vary` header; if `Vary: *` the entry is unstorable.
7. The cache MUST evict the least-recently-used entry(s) to stay under `max_bytes` and `max_entries` after a store.
8. Storing a newer response for an existing key MUST replace the old entry.

### FR-RC-5: Lookup (Find)

1. The cache MUST return an entry for a given key if:
   - An entry exists for the key, AND
   - The entry is fresh (current age < freshness lifetime), AND
   - Vary conditions match the request headers (if applicable), AND
   - The entry has not been explicitly invalidated.
2. If the entry exists but is stale, the cache MUST return `None` and the caller (CacheFilter) decides on revalidation.
3. The `last_access` field MUST be updated on every cache hit.
4. Lookup MUST be O(log n) amortized per shard (the shard uses `Map.Make` internally; typical shard sizes are ~512 entries, making this cost negligible).

### FR-RC-6: Freshness and TTL

1. Freshness is computed as `freshness_lifetime > current_age`.
2. `current_age` follows a simplified model: `(now - stored_at) + initial_age`. The full RFC 9111 §4.2.3 `corrected_initial_age` computation (which involves `Age` header correction and request-vs-response delay estimate) is intentionally omitted; the simpler formula is sufficient for origin-cache use where the response-delay component is negligible.
3. `freshness_lifetime` is computed from `CacheControl.freshness_lifetime` (FR-CACHE-CONTROL-5).
4. If no explicit freshness is present, the entry is considered immediately stale (heuristic freshness is not implemented — the caller may override via `policy` in CacheFilter).

### FR-RC-7: Invalidation

1. `invalidate_url key` — remove a single entry by key.
2. `invalidate_pattern pattern` — remove all entries whose path matches a glob pattern. Supported wildcards: `*` (any sequence of characters), `?` (any single character). `**` (recursive wildcard) is NOT supported; use `*` which already matches across path separators.
3. `invalidate_tag tag` — remove all entries that have the specified tag in their `tags` list.
4. Invalidation MUST propagate to the correct shard and remove entries atomically within that shard.

### FR-RC-8: Purge

1. `purge_expired` — remove all stale entries without affecting fresh entries (useful for periodic maintenance).
2. `clear` — remove all entries unconditionally.

### FR-RC-9: Statistics

The cache MUST expose statistics:

| Field | Description |
|---|---|
| `entries` | Number of entries currently stored |
| `size_bytes` | Total byte size of stored entries |
| `hits` | Lifetime hit count per shard (summed) |
| `misses` | Lifetime miss count per shard (summed) |
| `evictions` | Lifetime eviction count |

### FR-RC-10: Thread Safety

1. Each shard MUST be independent, protected by a single `Atomic.t` that is swapped via `Atomic.compare_and_set` for store/evict operations.
2. Lookups MUST NOT block stores in other shards.
3. No mutex or lock may be used (lock-free via `Atomic` operations).
4. Concurrent access from OCaml 5 domains MUST be safe (no data races).

### FR-RC-11: Vary Header Matching

1. The cache MUST store a snapshot of request header values for each header named in the response `Vary` header.
2. On lookup, request header values MUST be compared against the stored snapshot.
3. Mismatch on any Vary header produces a cache miss.
4. `Vary: *` prevents storage entirely (unsafe for shared cache per RFC 9110 §14.1).