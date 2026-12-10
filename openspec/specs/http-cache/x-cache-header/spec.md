# HTTP Cache: X-Cache Header Specification

## Purpose

A non-standard `X-Cache` response header for cache-hit/miss/revalidation traceability, used by CacheFilter and visible to API consumers and debugging tools.

## Requirements

### Requirement: Header registration

The `X-Cache` header MUST be registered in the generated header enumeration so that `Headers.X_Cache` is a valid `Headers.header` value.

#### Scenario: X_Cache is a valid header constant

- **WHEN** the header enumeration is generated
- **THEN** `Headers.X_Cache` is defined and recognised

### Requirement: Header values on responses

The `X-Cache` header MUST be set on all synchronous responses processed by CacheFilter. The canonical values are defined in the CacheFilter spec. No other module should set this header.

Note: stream-tap success (body buffered and cached after stream close) does NOT retroactively modify the already-sent response headers — the client sees `"MISS, streaming"` from the initial response; subsequent cache hits see `"HIT"`.

#### Scenario: Filtered response includes X-Cache

- **WHEN** a response is processed by CacheFilter
- **THEN** it includes an `X-Cache` header

### Requirement: Multiple cache layers

Multiple cache layers (e.g., CDN upstream + origin) are expected to produce multiple `X-Cache` header lines. The filter MUST set a single `X-Cache` line per response.

#### Scenario: Single X-Cache line per response

- **WHEN** CacheFilter sets the X-Cache header
- **THEN** it sets exactly one value (replaces any existing)

### Requirement: No functional effect

The `X-Cache` header MUST NOT affect caching behavior, response processing, or client-visible semantics beyond the header value itself.

#### Scenario: X-Cache is informational only

- **WHEN** a response includes `X-Cache: HIT`
- **THEN** the cache header does not change the response semantics