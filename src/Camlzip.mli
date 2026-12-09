
val filter :
  ?compress_above:int ->
  ?buf_size:int -> unit -> Input.t Route.Filter.t
(** Filter responsible for deflate compression/decompression.

    When used together with {!Simple_httpd.CacheFilter.filter},
    this filter should be on the inside using {!Route.Filter.compose_cross}:
    {[
      Filter.compose_cross camlzip_filter cache_filter
    ]}
    This ensures that the cached response is the already-compressed
    representation, and the cache key includes the normalized
    Accept-Encoding for Vary matching. *)

val deflate_string : ?buf_size:int -> string -> string
(** zlib string compression *)

val accept_deflate : 'a Request.t -> bool
(** check if request accept deplate *)

val file_deflate : string -> string -> unit
