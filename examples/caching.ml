(* caching.ml: example demonstrating the HTTP caching system *)
open Simple_httpd

(** Default address and port *)
let addr = ref "127.0.0.1"
let port = ref 8083
let top_dir = ref "/tmp"

let args, parameters = Server.args ()

let () =
  Arg.parse (Arg.align ([
      "--addr", Arg.Set_string addr, " set address";
      "-a", Arg.Set_string addr, " set address";
      "--port", Arg.Set_int port, " set port";
      "-p", Arg.Set_int port, " set port";
      "--dir", Arg.Set_string top_dir, " set the top dir for file path";
    ] @ args)) (fun _ -> raise (Arg.Bad "")) "caching [option]*"

let listens = [Address.make ~addr:!addr ~port:!port ()]
let server = Server.create parameters ~listens

(** Create a shared response cache *)
let cache = ResponseCache.create ()

(** Cache filter with default settings *)
let cache_filter = CacheFilter.filter ~cache ()

(** Override policy for dynamic pages: 30 second TTL *)
let override_policy =
  CacheFilter.Override { ttl = Some 30.0; public = true; tags = ["dynamic"] }

(** Dynamic page with TTL policy *)
let _ =
  Server.add_route_handler ~meth:GET server
    ~filter:(CacheFilter.filter ~cache ~policy:(fun _ -> override_policy) ())
    Route.(exact "dynamic" @/ return)
    (fun _req ->
       let body = Printf.sprintf "Dynamic page generated at %s\n"
                    (Util.date_of_epoch (Unix.gettimeofday ())) in
       Response.make_string body)

(** Route that returns a cacheable status page *)
let _ =
  Server.add_route_handler ~meth:GET server ~filter:cache_filter
    Route.(exact "status" @/ return)
    (fun _req ->
       let body = "This is a cacheable status page.\n" in
       Response.make_string body)

(** Invalidation route: invalidates cache on POST or GET *)
let _ =
  Server.add_route_handler server
    ~filter:(CacheFilter.invalidating ~cache ~tags:["dynamic"] ())
    Route.(exact "invalidate" @/ return)
    (fun _req ->
       let body = Printf.sprintf "Cache invalidated at %s\n"
                    (Util.date_of_epoch (Unix.gettimeofday ())) in
       Response.make_string body)

(** Cache statistics endpoint *)
let _ =
  Server.add_route_handler server ~filter:cache_filter
    Route.(exact "cache-stats" @/ return)
    (fun _req ->
       let s = ResponseCache.stats cache in
       let body =
         Printf.sprintf
           "hits: %d\nmisses: %d\nstores: %d\nevictions: %d\n\
            invalidations: %d\nentries: %d\nbytes: %d\nhit_rate: %.2f\n"
           s.hits s.misses s.stores s.evictions
           s.invalidations s.entries s.bytes s.hit_rate
       in
       Response.make_string body)

(** Static files via Dir with caching *)
let _ =
  let vfs = Dir.vfs_of_dir !top_dir in
  Dir.add_vfs server
    ~filter:cache_filter
    ~config:(Dir.config ~download:true
               ~dir_behavior:Dir.Index_or_lists ())
    ~vfs:vfs
    ~prefix:"files"

let () =
  Array.iter (fun l ->
      let open Address in
      Printf.printf "listening on http://%s:%d\n%!" l.addr l.port)
    (Server.listens server);
  Server.run server