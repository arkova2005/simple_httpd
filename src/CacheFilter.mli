(** {1 Cache filter for {!Simple_httpd} routes}

    A {{!Route.Filter.t} filter} that caches GET/HEAD responses using
    {!ResponseCache.t} and supports tag-based invalidation for write routes.

    Usage:
    {[
      let cache = ResponseCache.create () in
      let cf = CacheFilter.filter ~cache () in
      Server.add_route_handler ~filter:cf ... route handler
    ]} *)

type policy =
  | Auto
  (** Respect the handler's [Cache-Control] headers. *)
  | Bypass
  (** Skip caching for this route entirely. *)
  | Override of {
      ttl : float option;
      (** Override freshness lifetime in seconds (None = use handler's headers). *)
      public : bool;
      (** Treat as public even if handler sends [private]. *)
      tags : string list;
      (** Tags to attach to cached entries. *)
    }
(** Cache policy for a route. *)

val filter :
  ?cache:ResponseCache.t ->
  ?policy:(Input.t Request.t -> policy) ->
  ?rules:(string * policy) list ->
  ?ignore_cookies:bool ->
  ?honor_request_cc:bool ->
  ?cache_streams_up_to:int ->
  unit ->
  Input.t Route.Filter.t
(** Create a cache filter.

    @param cache the shared {!ResponseCache.t}. Creates a default one if omitted.
    @param policy a function that determines the policy per-request.
    @param rules glob-based rules (first match wins) for path-based policies.
    @param ignore_cookies if [true], requests with [Cookie] may be served from cache.
    @param honor_request_cc if [true], [Cache-Control: no-cache/no-store] in
      the request bypasses the cache.
    @param cache_streams_up_to maximum size in bytes for caching [Stream] bodies.
      Default: 0 (disabled). Streams larger than this are not cached.

    The filter is a {{!Route.Filter.compose_cross}cross filter} and should be
    the outermost filter on the route.

    When combining with {!Simple_httpd_camlzip.Simple_httpd_camlzip.filter},
    use {!Route.Filter.compose_cross} with camlzip on the inside:
    {[
      Filter.compose_cross Simple_httpd_camlzip.filter (cache_filter ~cache ())
    ]}
    This way the cached entry stores the already-compressed representation,
    and the cache key includes the normalized Accept-Encoding for proper Vary
    matching. *)

val invalidating :
  ?cache:ResponseCache.t ->
  ?tags:string list ->
  unit ->
  Input.t Route.Filter.t
(** Create a filter for write routes (PUT, DELETE, POST) that invalidates
    the request URL and optionally tagged entries on successful (2xx/3xx)
    responses.

    @param cache shared cache instance.
    @param tags additional tags to invalidate.
    Per RFC 9111 §4.4, successful write responses invalidate the URL. *)