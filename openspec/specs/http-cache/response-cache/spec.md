# HTTP Cache: Response Cache Specification

## Purpose

Thread-safe in-memory storage of HTTP response entries with TTL, LRU eviction, Vary-based variant selection, and tag-based or pattern-based invalidation for a shared-cache subsystem.

## Requirements

### Requirement: Cache entry data model

A cache entry MUST store the following fields: code, headers, body, stored_at, initial_age, etag, last_modified, cc, vary snapshot, tags, size, and last_access as an `Atomic.t float`.

#### Scenario: Entry stores all required fields

- **WHEN** a response is stored in the cache
- **THEN** all twelve fields of the entry record are populated

### Requirement: Cache key

A cache key MUST be `{ host : string; path : string }` where:

1. `path` is the URL-decoded path with query parameters sorted alphabetically by key.
2. The host and path together uniquely identify a cached resource.

#### Scenario: Query parameters sorted

- **WHEN** a cache key is created from `?b=2&a=1`
- **THEN** the path stores the sorted form `?a=1&b=2`

### Requirement: Cache configuration

The cache MUST be configurable with: max_bytes (default 64 MiB), max_entries (8192), max_entry_bytes (4 MiB), shards (16), now clock function, and shared flag (default true).

#### Scenario: Default configuration is reasonable

- **WHEN** a cache is created with no configuration
- **THEN** it uses the documented defaults

### Requirement: Store responses

1. The cache MUST accept a response for storage with its key and optional tags.
2. An entry MUST NOT be stored if the response body size exceeds `max_entry_bytes`.
3. The cache MUST evict the least-recently-used entry(s) to stay under `max_bytes` and `max_entries` after a store.
4. Storing a newer response for an existing key MUST replace the old entry (matching by Vary variant).

Lookup is O(log n) per shard (the shard uses `Map.Make` internally; typical shard sizes are ~512 entries, making this cost negligible).

#### Scenario: Entry exceeds max_entry_bytes

- **WHEN** an entry with body larger than `max_entry_bytes` is added
- **THEN** the entry is NOT stored

#### Scenario: LRU eviction on overflow

- **WHEN** storing an entry would exceed `max_bytes`
- **THEN** the least-recently-used entries are evicted until under the limit

### Requirement: Lookup responses

1. The cache MUST return an entry for a given key if:
   - An entry exists for the key, AND
   - The entry is fresh (current age < freshness lifetime), AND
   - Vary conditions match the request headers (if applicable).
2. If the entry exists but is stale, the cache MUST return `\`Stale` (the caller decides on revalidation).
3. The `last_access` field MUST be updated on every cache hit.

#### Scenario: Fresh entry returned on match

- **WHEN** a fresh entry exists for the key and Vary matches
- **THEN** the cache MUST return `\`Fresh`

#### Scenario: Stale entry returned for revalidation

- **WHEN** an expired entry exists for the key
- **THEN** the cache MUST return `\`Stale`

#### Scenario: Miss when no entry found

- **WHEN** no entry exists for the key
- **THEN** the cache MUST return `\`Miss`

### Requirement: Freshness computation

1. Freshness is computed as `freshness_lifetime > current_age`.
2. `current_age` follows a simplified model: `(now - stored_at) + initial_age`. The full RFC 9111 §4.2.3 correction is omitted as negligible for origin-cache use.
3. `freshness_lifetime` is computed from `CacheControl.freshness_lifetime`.
4. If no explicit freshness is present, the entry is considered immediately stale.

#### Scenario: Fresh entry has age less than lifetime

- **WHEN** an entry's age is less than its freshness lifetime
- **THEN** it is considered fresh

### Requirement: Invalidation

1. `invalidate_url key` — remove a single entry by key.
2. `invalidate_pattern pattern` — remove all entries whose path matches a glob pattern. Supported wildcards: `*` (any sequence of characters), `?` (any single character). `**` (recursive wildcard) is NOT supported.
3. `invalidate_tag tag` — remove all entries that have the specified tag.
4. Invalidation MUST be atomic per shard.

#### Scenario: Invalidate by URL

- **WHEN** a single URL is invalidated
- **THEN** its entry is removed from the cache

#### Scenario: Invalidate by glob pattern

- **WHEN** a pattern `/images/*` is used
- **THEN** all entries with paths under `/images/` are removed

#### Scenario: Invalidate by tag

- **WHEN** a tag is invalidated
- **THEN** all entries with that tag are removed

### Requirement: Purge expired entries

1. `purge_expired` — remove all stale entries without affecting fresh entries.
2. `clear` — remove all entries unconditionally.

#### Scenario: Purge removes only stale entries

- **WHEN** `purge_expired` is called
- **THEN** fresh entries remain and stale entries are removed

### Requirement: Statistics

The cache MUST expose: entries count, size in bytes, hits, misses, stores, evictions, invalidations, and hit rate.

#### Scenario: Stats reflect cache activity

- **WHEN** hits and misses have occurred
- **THEN** `hit_rate` is computed as `hits / (hits + misses)`

### Requirement: Thread safety

1. Each shard MUST be independent, protected by a single `Atomic.t` that is swapped via CAS.
2. Lookups MUST NOT block stores in other shards.
3. No mutex or lock may be used (lock-free via `Atomic` operations).
4. Concurrent access from OCaml 5 domains MUST be safe.

#### Scenario: Concurrent stores in different shards

- **WHEN** two domains store entries in different shards simultaneously
- **THEN** both stores succeed without data races

### Requirement: Vary header matching

1. The cache MUST store a snapshot of request header values for each header named in the response `Vary` header.
2. On lookup, request header values MUST be compared against the stored snapshot.
3. Mismatch on any Vary header produces a cache miss.
4. `Vary: *` prevents storage entirely (handled by CacheFilter).

#### Scenario: Vary match succeeds

- **WHEN** request headers match the stored Vary snapshot
- **THEN** the cache returns the entry

#### Scenario: Vary mismatch produces miss

- **WHEN** request headers differ from the stored Vary snapshot
- **THEN** the cache returns `\`Miss`