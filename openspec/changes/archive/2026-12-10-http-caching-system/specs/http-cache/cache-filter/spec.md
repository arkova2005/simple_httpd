# Cache Filter for Route Integration

## Scope

A `Route.Filter.t` that intercepts GET/HEAD responses — serves fresh entries from cache, revalidates stale entries, caches handler responses on MISS, and invalidates entries on write routes. Integrates with `Simple_httpd.Route.Filter.Reply` for early response.

## Functional Requirements

### FR-CF-1: Cache Policy

The filter MUST support three per-route or per-host policies:

| Policy | Behavior |
|---|---|
| `Auto` | Respect the handler's `Cache-Control` headers for freshness and storability. |
| `Bypass` | Skip caching entirely for this route; the handler runs normally. |
| `Override { ttl; public; tags }` | Override freshness lifetime (optional), force `public` even if handler sends `private`, attach tags to cached entries. |

Policies may be assigned:
- Globally via `?policy:(Input.t Request.t -> policy)` function.
- By path prefix via `?rules:(string * policy) list` (longest prefix wins).

### FR-CF-2: GET/HEAD Interception

On a GET or HEAD request, the filter MUST:

1. **Cache lookup**: Check `ResponseCache.find` for a fresh entry.
2. **HIT**: Return cached response immediately via `Route.Filter.Reply` (short-circuit — handler is NOT called). The `X-Cache` header MUST be set to `"HIT"`.
3. **Stale entry found**: Attempt revalidation (FR-CF-3).
4. **MISS (no entry)**: Forward to handler, then attempt to cache the response (FR-CF-4).
5. **Bypass**: Forward to handler without cache interaction. `X-Cache` set to `"MISS, bypassed"`.

### FR-CF-3: Revalidation

When a stale entry exists:

1. If the cached entry has an ETag, set `If-None-Match` header on the revalidation request.
2. If the cached entry has a `Last-Modified`, set `If-Modified-Since` header on the revalidation request.
3. Forward the revalidation request to the handler.
4. **304 Not Modified**: Return cached body with updated headers (merged from 304 response) and update the cache entry. `X-Cache` set to `"HIT, revalidated"`.
5. **Not 304**: Forward the new response to the client and cache it. `X-Cache` set to `"MISS, revalidated"`.

### FR-CF-4: Caching Handler Responses

On a MISS or non-304 response:

1. Check if the response is cacheable (status, Cache-Control, body size).
2. Store the response in the cache with appropriate tags.
3. `X-Cache` set to `"MISS, stored"` when stored, or `"MISS, uncacheable"` when not storable.

### FR-CF-5: Stream Tap

For chunked/streaming responses with no `Content-Length`:

1. The filter MUST tap the response stream up to a configurable `cache_streams_up_to` bytes (default: 0 = disabled).
2. If the total streamed body fits within the limit, the response body is buffered and cached.
3. If the body exceeds the limit, the response is NOT cached and passes through to the client normally.
4. On stream-tap success: the cached entry is stored via `ResponseCache.add` after the stream closes. The response headers have already been sent, so **no `X-Cache` header change is applied retroactively** — the client sees `"MISS, streaming"` (set when the stream response was constructed). The cached entry is usable by subsequent requests.
5. On stream-tap failure (exceeds limit): `X-Cache` set to `"MISS, streaming"`.

### FR-CF-6: Request Cache-Control Honor

When `?honor_request_cc:true` (default), the filter MUST respect the following request Cache-Control directives:

1. `no-cache` — bypass the cache for this request (handler is called directly; the response is still cached on MISS if cacheable). Full revalidation (INM/IMS propagation) is NOT implemented — no-cache is treated equivalently to no-store for the lookup path, but responses may still be stored.
2. `no-store` — bypass the cache entirely for this request (neither served from cache nor stored).
3. `max-age=0` — **NOT implemented** (treated as no directive). The filter only checks `no-cache` and `no-store` from the request Cache-Control.
4. `min-fresh=N` — **NOT implemented**. All fresh entries are served regardless of remaining freshness.
5. `only-if-cached` — **NOT implemented**. The filter does not return 504 Gateway Timeout on miss.

**Design rationale**: The implemented subset (`no-cache` and `no-store`) covers the common cases where clients need to opt out of caching. The remaining directives (`max-age=0`, `min-fresh`, `only-if-cached`) are rarely used in practice and can be added later without breaking changes.

### FR-CF-7: Cookie and Authorization Bypass

When `?ignore_cookies:false` (default), the filter MUST treat responses with `Set-Cookie` as uncacheable.

Requests with an `Authorization` header MUST bypass the cache unless the response has `Cache-Control: public`.

### FR-CF-8: Invalidating Filter (Write Routes)

A companion function `invalidating` MUST create a filter for write methods (PUT, DELETE, POST, PATCH):

1. After the handler returns a 2xx or 3xx response, invalidate the request URL in the cache.
2. Tags for invalidation are provided as the `tags` parameter to `invalidating`. The `X-Cache-Tags` response header is **NOT** automatically read for tag invalidation — the caller must explicitly specify tags.
3. The invalidation response MUST still pass through to the client (filter does not short-circuit).
4. Does NOT cache the write response itself.

### FR-CF-9: X-Cache Header Values

The filter MUST set the `X-Cache` header on every response it processes:

| Value | Condition |
|---|---|
| `"HIT"` | Fresh entry served from cache (no handler call) |
| `"HIT, revalidated"` | Stale entry revalidated with 304 |
| `"MISS, bypassed"` | Policy is `Bypass` or request-side bypass (Authorization, Cookie, no-cache/no-store) |
| `"MISS, revalidated"` | Stale entry revalidated with non-304 |
| `"MISS, uncacheable"` | Response not cacheable (non-cacheable status code) |
| `"MISS, stored"` | Response stored in cache |
| `"MISS, streaming"` | Response streamed beyond cache limit (or stream-tap in progress; no retroactive update on success) |
| `"MISS, has Set-Cookie"` | Response has Set-Cookie and `ignore_cookies` is false |
| `"MISS, Vary: *"` | Response has `Vary: *` |
| `"MISS, not cached (file/void)"` | Response is File.t or void body |