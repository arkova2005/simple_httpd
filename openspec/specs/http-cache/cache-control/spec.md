# HTTP Cache: Cache-Control Specification

## Purpose

Parse, serialize, and compute freshness lifetime and storability from Cache-Control and Expires HTTP headers per RFC 9111 §5.2.

## Requirements

### Requirement: Parse Cache-Control headers

The system MUST parse a single `Cache-Control` header value string into a structured representation with the following directives:

| Directive | Type | Notes |
|---|---|---|
| `max-age` | integer (seconds) | Quoted values (`max-age="60"`) MUST be accepted. Duplicates: last wins. |
| `s-maxage` | integer (seconds) | Same quoting/duplicate rules as `max-age`. |
| `no-cache` | boolean | Optional field list (e.g., `no-cache="Set-Cookie"`) sets `no_cache = true`. Note: the accompanying field-list values are NOT preserved in extensions; only the boolean flag is recorded. |
| `no-store` | boolean | — |
| `private` | boolean | Optional field list is ignored; only the boolean flag is recorded. |
| `public` | boolean | — |
| `must-revalidate` | boolean | — |
| `proxy-revalidate` | boolean | — |
| `no-transform` | boolean | — |
| Extensions | `(string * string option) list` | Unknown directives and field-list values preserved as-is. |

1. Directive names MUST be case-insensitive.
2. Unknown directives MUST be preserved in the `extensions` list rather than discarded.
3. Non-numeric or overflow values (outside `[0, 2^31-1]`) for numeric directives MUST be treated as absent (per RFC 9111 §4.2.1 stale-freshness signal).
4. Leading/trailing whitespace on each directive token and its value MUST be trimmed.
5. An empty string or string with no recognized directives MUST produce a value with all flags `false` and `None` optionals.

#### Scenario: Parse max-age directive

- **WHEN** the system parses `"max-age=60"`
- **THEN** it MUST produce a value with `max_age = Some 60` and no other directives set

#### Scenario: Parse quoted numeric value

- **WHEN** the system parses `"max-age=\"60\""`
- **THEN** it MUST produce the same result as `"max-age=60"`

#### Scenario: Parse overflow value as absent

- **WHEN** the system parses `"max-age=999999999999"`
- **THEN** it MUST treat `max_age` as `None`

#### Scenario: Parse multiple directives

- **WHEN** the system parses `"public, max-age=3600, no-cache"`
- **THEN** it MUST set `public = true`, `max_age = Some 3600`, `no_cache = true`

#### Scenario: Case-insensitive directive names

- **WHEN** the system parses `"MAX-AGE=60"`
- **THEN** it MUST treat it equivalently to `"max-age=60"`

#### Scenario: Unknown directive preserved in extensions

- **WHEN** the system parses `"stale-while-revalidate=86400"`
- **THEN** it MUST preserve it as `("stale-while-revalidate", Some "86400")` in extensions

#### Scenario: Empty string produces empty value

- **WHEN** the system parses `""`
- **THEN** it MUST produce a value with all flags `false` and all optionals `None`

### Requirement: Serialize Cache-Control headers

The system MUST serialize a structured `Cache-Control` value to a canonical string:

1. Directives MUST appear in a stable, deterministic order.
2. Boolean directives with value `false` MUST be omitted.
3. Option-valued directives MUST only appear when `Some`.
4. Extensions MUST be appended after known directives, in insertion order.
5. The output MUST be a valid `Cache-Control` header value per RFC 9111 §5.2.

#### Scenario: Serialize with all directives

- **WHEN** all directives are set to their non-default values
- **THEN** the output MUST contain every known directive in the canonical order followed by extensions

#### Scenario: Serialize empty value produces empty string

- **WHEN** no directives are set
- **THEN** the output MUST be an empty string

### Requirement: Parse and serialize Expires header

The system MUST parse and serialize the `Expires` header:

1. Parse an HTTP-date string into a `float` epoch value.
2. Serialize a `float` epoch value into an RFC 7231 §7.1.1.1 IMF-fixdate string.
3. A date of `0` (epoch) MUST serialize to `"Thu, 01 Jan 1970 00:00:00 GMT"`.
4. Invalid date strings MUST return `None` on parse.

#### Scenario: Parse valid Expires date

- **WHEN** the system parses `"Wed, 21 Oct 2015 07:28:00 GMT"`
- **THEN** it MUST return the corresponding Unix timestamp

#### Scenario: Parse invalid Expires date

- **WHEN** the system parses `"not-a-date"`
- **THEN** it MUST return `None`

### Requirement: Extract and set Cache-Control from headers

Given an `Headers.t` value, the system MUST:

1. Extract and parse the first `Cache-Control` header (case-insensitive).
2. Extract and parse the first `Expires` header (case-insensitive).
3. Set a `Cache-Control` header into a header list (replacing any existing value).
4. Set an `Expires` header into a header list (replacing any existing value).

#### Scenario: Extract Cache-Control from header list

- **WHEN** a header list contains a `Cache-Control` entry
- **THEN** the system MUST parse it and return the structured value

### Requirement: Compute freshness lifetime

The system MUST compute the freshness lifetime in seconds from a `Cache-Control` value and optional `Expires` and `Date` values:

1. If `s-maxage` is present and the cache is shared, use `s-maxage`.
2. Else if `max-age` is present, use `max-age`.
3. Else if `Expires` and `Date` are both present, use `Expires - Date`.
4. Otherwise, apply heuristic freshness per RFC 9111 §4.2.1: **10% of (Date − Last-Modified)**. If `Date` or `Last-Modified` is missing, return `None` (immediately stale).
5. A non-positive result from (Expires − Date) or (Date − Last-Modified) MUST return `None`.

#### Scenario: Shared cache uses s-maxage

- **WHEN** the cache is shared and `s-maxage=120` is present with `max-age=60`
- **THEN** the freshness lifetime MUST be 120 seconds

#### Scenario: Non-shared cache uses max-age

- **WHEN** the cache is non-shared and `max-age=60` is present
- **THEN** the freshness lifetime MUST be 60 seconds

#### Scenario: No explicit freshness returns None

- **WHEN** no Cache-Control directives and no Expires/Date headers are present
- **THEN** the freshness lifetime MUST be `None`

### Requirement: Determine response storability

The system MUST determine whether a response with given `Cache-Control` values is storable by a shared cache (at the `CacheControl` level; response-code checks are handled by CacheFilter):

1. `no-store` ⇒ not storable.
2. `private` in a shared cache ⇒ not storable.
3. Otherwise ⇒ storable.

#### Scenario: no-store prevents storage

- **WHEN** `no-store` is set
- **THEN** `is_storable` MUST return `false`

#### Scenario: private in shared cache prevents storage

- **WHEN** `private` is set and cache is shared
- **THEN** `is_storable` MUST return `false`

#### Scenario: public is storable

- **WHEN** `public` is set
- **THEN** `is_storable` MUST return `true`