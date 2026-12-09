(** {1 Response cache}

    Thread-safe in-memory HTTP response cache with sharded {{!Atomic.t} Atomic}
    storage, TTL, LRU eviction, Vary support, and tag-based invalidation. *)

type key = {
  host : string;
  path : string;
}
(** Cache key: host and path (with query sorted). *)

type entry = {
  code : Response_code.t;
  headers : Headers.t;
  body : string;
  stored_at : float;
  initial_age : float;
  etag : ETag.t option;
  last_modified : float option;
  cc : CacheControl.t;
  vary : (Headers.header * string) list;
  tags : string list;
  size : int;
  last_access : float Atomic.t;
}
(** A cached response entry.
    - [headers] excludes hop-by-hop, Set-Cookie, Age, Content-Length.
    - [body] is a plain [string] (immutable, safe to share across domains).
    - [vary] is a snapshot of request header values for Vary matching.
    - [last_access] is an {{!Atomic.t} Atomic.t} updated on HIT without CAS. *)

type config = {
  max_bytes : int;
  max_entries : int;
  max_entry_bytes : int;
  shards : int;
  now : unit -> float;
  shared : bool;
}
(** Cache configuration.
    - [max_bytes]: total byte limit across all shards.
    - [max_entries]: maximum number of cache entries.
    - [max_entry_bytes]: maximum size of a single entry body.
    - [shards]: number of shards for concurrency.
    - [now]: clock function (allows testing without sleep).
    - [shared]: whether this is a shared (public) cache. *)

val default_config : config
(** Default configuration:
    - 64 MB max
    - 8192 entries
    - 4 MB per entry
    - 16 shards
    - [Unix.gettimeofday] as clock
    - shared = true *)

type t
(** The cache instance. *)

val make_key : host:string -> string -> key
(** Build a cache key from host and path.
    The query part of the path is sorted so that [?a=1&b=2] and [?b=2&a=1]
    map to the same key. *)

val create : ?config:config -> unit -> t
(** Create a new response cache. *)

val find : t -> key -> req_headers:Headers.t ->
  [`Fresh of entry | `Stale of entry | `Miss]
(** Look up a cached response.
    - [`Fresh e]: a fresh (non-expired) entry matching Vary was found.
    - [`Stale e]: an expired entry matching Vary was found.
    - [`Miss]: no matching entry found.
    On hit (Fresh or Stale), [last_access] is updated. *)

val add : t -> key -> ?tags:string list -> entry -> unit
(** Add or replace a cached response.
    If [max_bytes] or [max_entries] is exceeded, LRU entries are evicted.
    @param tags optional list of tags for group invalidation. *)

val invalidate_url : t -> key -> unit
(** Invalidate all Vary variants for a URL. *)

val invalidate_pattern : t -> string -> int
(** Invalidate all URLs whose path matches the glob pattern
    (supports [*] and [?]). Returns the number of invalidated keys. *)

val invalidate_tag : t -> string -> int
(** Invalidate all entries with the given tag. Returns the count. *)

val clear : t -> unit
(** Remove all entries from the cache. *)

val purge_expired : t -> unit
(** Remove all expired entries. *)

type stats = {
  hits : int;
  misses : int;
  stores : int;
  evictions : int;
  invalidations : int;
  entries : int;
  bytes : int;
  hit_rate : float;
}

val stats : t -> stats
(** Cache statistics.
    [hit_rate] is [hits / (hits + misses)] or [0.] if no requests. *)
