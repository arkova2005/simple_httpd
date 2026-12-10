# HTTP Cache: ETag Specification

## Purpose

Generate, parse, compare, and evaluate conditional ETag headers (If-Match, If-None-Match, If-Modified-Since, If-Unmodified-Since) per RFC 9110 §8.8.3 and §13.2.2.

## Requirements

### Requirement: ETag data model

An ETag value MUST be represented as a pair of:

- `weak : bool` — whether this is a weak ETag (`W/"..."`) or strong (`"..."`)
- `value : string` — the opaque tag string (without quotes or `W/` prefix)

#### Scenario: Strong ETag construction

- **WHEN** `strong "x"` is called
- **THEN** it MUST produce `{ weak = false; value = "x" }`

#### Scenario: Weak ETag construction

- **WHEN** `weak "x"` is called
- **THEN** it MUST produce `{ weak = true; value = "x" }`

### Requirement: Parse ETag values

1. `parse` a single ETag string:
   - `"\"x\""` ⇒ `{ weak = false; value = "x" }`.
   - `"W/\"x\""` ⇒ `{ weak = true; value = "x" }`.
   - Invalid input (empty, missing quotes, bad prefix) ⇒ `None`.
2. `parse_list` a comma-separated list of ETags:
   - `"*"` ⇒ `\`Any`.
   - `"\"a\", W/\"b\""` ⇒ `\`Tags [ strong "a"; weak "b" ]`.
   - Empty pieces between commas MUST be filtered out.

#### Scenario: Parse strong ETag

- **WHEN** the system parses `"\"x\""`
- **THEN** it MUST return a strong ETag with value `"x"`

#### Scenario: Parse weak ETag

- **WHEN** the system parses `"W/\"x\""`
- **THEN** it MUST return a weak ETag with value `"x"`

#### Scenario: Parse invalid ETag returns None

- **WHEN** the system parses `"invalid"`
- **THEN** it MUST return `None`

#### Scenario: Parse list of ETags

- **WHEN** the system parses `"\"a\", W/\"b\""`
- **THEN** it MUST return `\`Tags [strong "a"; weak "b"]`

#### Scenario: Parse wildcard list

- **WHEN** the system parses `"*"`
- **THEN** it MUST return `\`Any`

### Requirement: Serialize ETag values

1. `to_string { weak = false; value = "x" }` ⇒ `"\"x\""`.
2. `to_string { weak = true; value = "x" }` ⇒ `"W/\"x\""`.

#### Scenario: Serialize strong ETag

- **WHEN** a strong ETag with value `"x"` is serialized
- **THEN** the output MUST be `"\"x\""`

#### Scenario: Serialize weak ETag

- **WHEN** a weak ETag with value `"x"` is serialized
- **THEN** the output MUST be `"W/\"x\""`

### Requirement: Compare ETag values

1. `strong_equal a b` — both tags MUST be strong and have identical `value`.
2. `weak_equal a b` — `value` MUST match regardless of `weak` flag.

#### Scenario: Strong equal requires both strong

- **WHEN** comparing a strong and a weak ETag with the same value
- **THEN** `strong_equal` MUST return `false`

#### Scenario: Weak equal ignores weakness

- **WHEN** comparing a strong and a weak ETag with the same value
- **THEN** `weak_equal` MUST return `true`

### Requirement: Generate content-based ETag values

The system MUST generate content-based ETag values:

1. `of_string s` — produce a strong ETag by hashing the string.
2. Supported hash algorithms: `Md5`, `Sha1`, `Sha256`.
3. Default algorithm is SHA-256.
4. An incremental `hasher` is available for streaming content: returns a pair `(feed, result)` where `feed s` feeds a chunk and `result ()` finalises the ETag.

#### Scenario: Default algorithm is SHA-256

- **WHEN** `of_string` is called without specifying `algo`
- **THEN** the ETag is generated using SHA-256

#### Scenario: Incremental hasher produces consistent ETag

- **WHEN** content is fed chunk by chunk via `hasher`
- **THEN** the final ETag MUST match `of_string` on the concatenated content

### Requirement: Evaluate conditional requests

The system MUST evaluate conditional request headers per RFC 9110 §13.2.2:

1. **If-Match** — fail with 412 Precondition Failed when:
   - `*` and current ETag is `None`, or
   - non-`*` list does not contain the current ETag (strong comparison).
2. **If-Unmodified-Since** — fail with 412 when `last_modified > if_unmodified_since` (within 1-second tolerance).
3. **If-None-Match** — return 304 Not Modified when:
   - `*` and current ETag is not `None`, or
   - non-`*` list contains the current ETag (weak comparison).
4. **If-Modified-Since** — return 304 when `last_modified <= if_modified_since` (within 1-second tolerance) AND If-None-Match was absent or passed.

#### Scenario: If-Match fails on non-matching strong ETag

- **WHEN** `If-Match: "x"` and current ETag is `strong "y"`
- **THEN** the verdict MUST be `Precondition_failed`

#### Scenario: If-None-Match returns NotModified on match

- **WHEN** `If-None-Match: "x"` and current ETag is `strong "x"` and method is GET
- **THEN** the verdict MUST be `Not_modified`

#### Scenario: If-Modified-Since returns NotModified

- **WHEN** `If-Modified-Since` date is later than or equal to `last_modified` and no `If-None-Match` is present
- **THEN** the verdict MUST be `Not_modified`

### Requirement: If-None-Match header generation for revalidation

The system MUST generate an `If-None-Match` header value from an ETag via `to_string`. Joining multiple ETags with `", "` is the caller's responsibility. No dedicated list-joining function is exposed in the public API.

#### Scenario: Single ETag serialized as If-None-Match value

- **WHEN** a single ETag is serialized
- **THEN** the output is a valid `If-None-Match` header value