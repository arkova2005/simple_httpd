# X-Cache Header

## Scope

A non-standard `X-Cache` response header for cache-hit/miss/revalidation traceability. Used by the CacheFilter module and visible to API consumers and debugging tools.

## Functional Requirements

### FR-XCH-1: Header Registration

The `X-Cache` header MUST be registered in the generated header enumeration so that `Headers.X_Cache` is a valid `Headers.header` value.

### FR-XCH-2: Header Values

The `X-Cache` header MUST be set on all synchronous responses processed by CacheFilter. The canonical values are defined in FR-CF-9 (CacheFilter spec). No other module should set this header.

Note: stream-tap success (streamed body fully buffered and cached after stream close) does NOT retroactively modify the already-sent response headers — the client sees `"MISS, streaming"` from the initial response; subsequent cache hits for the same resource will see `"HIT"`.

### FR-XCH-3: Multiple Values

Multiple cache layers (e.g., CDN upstream + origin) are expected to produce multiple `X-Cache` header lines. The filter MUST set a single `X-Cache` line per response. Downstream caches may add their own lines; this is outside the scope of this module.

### FR-XCH-4: No Functional Effect

The `X-Cache` header MUST NOT affect caching behavior, response processing, or client-visible semantics beyond the header value itself. It is informational only.