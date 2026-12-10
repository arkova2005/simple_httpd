# ETag Header Handling

## Scope

ETag generation, parsing, strong/weak comparison, and conditional-request evaluation per RFC 9110 §8.8.3 (ETag) and §13.2.2 (conditional request evaluation order).

## Functional Requirements

### FR-ETAG-1: Data Model

An ETag value MUST be represented as a pair of:

- `weak : bool` — whether this is a weak ETag (`W/"..."`) or strong (`"..."`)
- `value : string` — the opaque tag string (without quotes or `W/` prefix)

### FR-ETAG-2: Construction

1. `strong "x"` MUST produce `{ weak = false; value = "x" }`.
2. `weak "x"` MUST produce `{ weak = true; value = "x" }`.

### FR-ETAG-3: Parsing

1. `parse` a single ETag string:
   - `"\"x\""` ⇒ `{ weak = false; value = "x" }`.
   - `"W/\"x\""` ⇒ `{ weak = true; value = "x" }`.
   - Invalid input (empty, missing quotes, bad prefix) ⇒ `None`.
2. `parse_list` a comma-separated list of ETags:
   - `"*"` ⇒ `\`Any`.
   - `"\"a\", W/\"b\""` ⇒ `\`Tags [ strong "a"; weak "b" ]`.
   - Empty pieces between commas MUST be filtered out.

### FR-ETAG-4: Serialization

1. `to_string { weak = false; value = "x" }` ⇒ `"\"x\""`.
2. `to_string { weak = true; value = "x" }` ⇒ `"W/\"x\""`.

### FR-ETAG-5: Comparison

1. `strong_equal a b` — both tags MUST be strong and have identical `value`.
2. `weak_equal a b` — `value` MUST match regardless of `weak` flag (strong vs. weak comparison per RFC 9110 §8.8.3).

### FR-ETAG-6: Content Hasher

The system MUST generate content-based ETag values:

1. `of_string ~hash:`\`Md5 path` — produce a strong ETag tagged with the hash type and path.
2. Supported hash algorithms: `Md5`, `Sha1`, `Sha256`.
3. Default algorithm is SHA-256. (Historical note: version 1.0 of the cache module used SHA-1 as the default; SHA-256 became the default starting from the spec-driven alignment pass.)

### FR-ETAG-7: Conditional Request Evaluation

The system MUST evaluate conditional request headers per RFC 9110 §13.2.2:

1. **If-Match** — fail with 412 Precondition Failed when:
   - `*` and current ETag is `None`, or
   - non-`*` list does not contain the current ETag (strong comparison).
2. **If-Unmodified-Since** — fail with 412 when `last_modified > if_unmodified_since` (within 1-second tolerance).
3. **If-None-Match** — return 304 Not Modified when:
   - `*` and current ETag is not `None`, or
   - non-`*` list contains the current ETag (weak comparison).
4. **If-Modified-Since** — return 304 when `last_modified <= if_modified_since` (within 1-second tolerance) AND If-None-Match was absent or passed.

### FR-ETAG-8: If-None-Match Header Generation

The system MUST generate an `If-None-Match` header value from an ETag by serializing it to its canonical string form (via `to_string`). This is used inline in CacheFilter when constructing revalidation requests. No dedicated list-joining function is exposed in the public API; the caller uses `to_string` on individual ETags and joins with `", "` as needed.