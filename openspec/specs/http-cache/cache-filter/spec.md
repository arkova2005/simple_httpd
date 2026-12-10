# HTTP Cache: Cache Filter Specification

## Purpose

A Route.Filter that serves cached GET/HEAD responses, revalidates stale entries, caches handler responses on MISS, and invalidates entries on write routes — integrating with `Route.Filter.Reply` for early response.

## Requirements

### Requirement: Cache policy

The filter MUST support three per-route or per-host policies:

| Policy | Behavior |
|---|---|
| `Auto` | Respect the handler's `Cache-Control` headers for freshness and storability. |
| `Bypass` | Skip caching entirely for this route; the handler runs normally. |
| `Override { ttl; public; tags }` | Override freshness lifetime (optional), force `public` even if handler sends `private`, attach tags to cached entries. |

Policies may be assigned globally via `?policy` function or by path prefix via `?rules` list.

#### Scenario: Auto policy uses handler headers

- **WHEN** the policy is `Auto` and the handler sends `Cache-Control: max-age=60`
- **THEN** the entry is cached with a 60-second TTL

#### Scenario: Bypass policy skips caching

- **WHEN** the policy is `Bypass`
- **THEN** the handler runs and the response is not cached

### Requirement: GET/HEAD interception

On a GET or HEAD request, the filter MUST:

1. Look up the cache via `ResponseCache.find`.
2. **HIT**: Return cached response via `Route.Filter.Reply` with `X-Cache: HIT`.
3. **Stale**: Attempt revalidation.
4. **MISS**: Forward to handler, then attempt caching.
5. **Bypass**: Forward without cache interaction; `X-Cache: MISS, bypassed`.

#### Scenario: HIT returns cached response early

- **WHEN** a fresh entry exists in the cache
- **THEN** the filter raises `Route.Filter.Reply` with the cached response and `X-Cache: HIT`

#### Scenario: MISS forwards to handler

- **WHEN** no cache entry exists
- **THEN** the handler is called and the response is stored if cacheable

### Requirement: Revalidation

When a stale entry exists:

1. Set `If-None-Match` if the cached entry has an ETag, or `If-Modified-Since` if it has Last-Modified.
2. Forward to the handler.
3. **304**: Return cached body with updated headers, update the cache entry. `X-Cache: HIT, revalidated`.
4. **Not 304**: Cache and return the new response. `X-Cache: MISS, revalidated`.

#### Scenario: 304 revalidates the cached entry

- **WHEN** the handler returns 304 for a stale entry
- **THEN** the cached body is returned with `X-Cache: HIT, revalidated`

### Requirement: Stream tap

For streaming responses, the filter taps the stream up to `cache_streams_up_to` bytes (default: 0 = disabled). If the total body fits within the limit, the response is buffered and cached after the stream closes. The response headers are sent before caching completes, so no retroactive X-Cache change is applied on success — the client sees `"MISS, streaming"`; subsequent cache hits see `"HIT"`.

#### Scenario: Stream cached when under limit

- **WHEN** the streamed body is smaller than `cache_streams_up_to`
- **THEN** the response is cached after the stream closes

#### Scenario: Stream not cached when over limit

- **WHEN** the streamed body exceeds `cache_streams_up_to`
- **THEN** the response is NOT cached

### Requirement: Request Cache-Control honor

When `?honor_request_cc:true` (default), the filter respects:

1. `no-cache` — bypass the cache for this request (handler is called directly; response is still cached on MISS if cacheable).
2. `no-store` — bypass the cache entirely (neither served nor stored).
3. `max-age=0`, `min-fresh=N`, `only-if-cached` — **NOT implemented** (treated as no directive).

#### Scenario: Request no-cache bypasses lookup

- **WHEN** the request includes `Cache-Control: no-cache`
- **THEN** the cache is bypassed and the handler is called

#### Scenario: Request no-store bypasses entirely

- **WHEN** the request includes `Cache-Control: no-store`
- **THEN** the response is not served from cache and not stored

### Requirement: Cookie and Authorization bypass

Requests with `Authorization` header bypass the cache. Responses with `Set-Cookie` are uncacheable when `ignore_cookies` is false (default).

#### Scenario: Authorization bypasses cache

- **WHEN** the request includes an `Authorization` header
- **THEN** the cache is bypassed for this request

### Requirement: Invalidating filter for writes

A companion `invalidating` function creates a filter for write methods (PUT, DELETE, POST, PATCH):

1. On 2xx/3xx response, invalidate the request URL.
2. Tags for invalidation are provided as the `tags` parameter. The `X-Cache-Tags` response header is NOT automatically read.
3. The response passes through (no short-circuit).
4. The write response itself is not cached.

#### Scenario: Write response invalidates URL

- **WHEN** a PUT request returns 200
- **THEN** the request URL is invalidated in the cache

### Requirement: X-Cache header values

The filter MUST set X-Cache on every synchronous response:

| Value | Condition |
|---|---|
| `"HIT"` | Fresh entry served from cache |
| `"HIT, revalidated"` | Stale entry revalidated with 304 |
| `"MISS, bypassed"` | Policy is Bypass or request-side bypass |
| `"MISS, revalidated"` | Stale entry revalidated with non-304 |
| `"MISS, uncacheable"` | Response not cacheable |
| `"MISS, stored"` | Response stored in cache |
| `"MISS, streaming"` | Stream response (may be cached later) |
| `"MISS, has Set-Cookie"` | Response has Set-Cookie |
| `"MISS, Vary: *"` | Response has `Vary: *` |
| `"MISS, not cached (file/void)"` | Response is File.t or void body |

#### Scenario: HIT header value

- **WHEN** a fresh entry is served from cache
- **THEN** the response includes `X-Cache: HIT`

#### Scenario: MISS stored header value

- **WHEN** a cacheable response is stored in the cache
- **THEN** the response includes `X-Cache: MISS, stored`