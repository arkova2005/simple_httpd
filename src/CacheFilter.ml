(** {1 Cache filter} *)

open Response_code

type policy =
  | Auto
  | Bypass
  | Override of {
      ttl : float option;
      public : bool;
      tags : string list;
    }


(* --- Stream tap --- *)

let cacheable_codes = [200; 203; 301; 308; 404; 410]

let is_cacheable_code code =
  let c = (code :> int) in
  List.mem c cacheable_codes

type tap_state = {
  buf : Buffer.t;
  mutable total : int;
  limit : int;
  mutable finished : bool;
}

let make_tap limit =
  let buf = Buffer.create 4096 in
  { buf; total = 0; limit; finished = false }

let tap_write state s ofs len =
  if not state.finished then
    let new_total = state.total + len in
    if new_total > state.limit then
      state.finished <- true
    else begin
      Buffer.add_substring state.buf s ofs len;
      state.total <- new_total
    end

let tap_result state =
  if state.finished then None
  else
    let s = Buffer.contents state.buf in
    if s = "" then None
    else Some s

(* --- Vary helpers --- *)

let normalize_accept_encoding value =
  let tokens = String.split_on_char ',' value in
  let tokens = List.map (fun s ->
      let s = String.trim s in
      match String.index s ';' with
      | i -> String.trim (String.sub s 0 i)
      | exception Not_found -> s
    ) tokens
  in
  let tokens = List.filter (fun s -> s <> "") tokens in
  let tokens = List.sort_uniq String.compare tokens in
  String.concat ", " tokens

let get_vary_snapshot vary_headers req_headers =
  List.map (fun h ->
      let value =
        match Headers.get h req_headers with
        | Some v ->
           if Headers.eq h Headers.Accept_Encoding then
             normalize_accept_encoding v
           else v
        | None -> ""
      in
      (h, value)
    ) vary_headers

let has_set_cookie headers =
  List.exists (fun (k, _) -> Headers.eq k Headers.Set_Cookie) headers

let rec resolve_policy rules policy_fn req =
  match policy_fn with
  | Some fn ->
     let p = fn req in
     if p <> Auto then p
     else
       begin match rules with
       | None -> Auto
       | Some rules ->
          let path = Request.path req in
          let rec try_rules = function
            | [] -> Auto
            | (pattern, p) :: rest ->
               if glob_match pattern path then p
               else try_rules rest
          in
          try_rules rules
       end
  | None ->
     match rules with
     | None -> Auto
     | Some rules ->
        let path = Request.path req in
        let rec try_rules = function
          | [] -> Auto
          | (pattern, p) :: rest ->
             if glob_match pattern path then p
             else try_rules rest
        in
        try_rules rules

and glob_match pattern s =
  let rec loop pi si =
    if pi >= String.length pattern then si >= String.length s
    else if si >= String.length s then
      pi = String.length pattern - 1 && pattern.[pi] = '*'
    else
      let pc = pattern.[pi] in
      let sc = s.[si] in
      if pc = '*' then
        let rec try_pos i =
          if i > String.length s then false
          else if loop (pi + 1) i then true
          else try_pos (i + 1)
        in
        try_pos si
      else if pc = '?' then
        loop (pi + 1) (si + 1)
      else if pc = sc then
        loop (pi + 1) (si + 1)
      else false
  in
  loop 0 0

(* --- Entry creation helpers --- *)

let make_cache_entry ~code ~headers ~body ~cc ~etag ~last_modified ~vary_snapshot ~tags ~now =
  let size = String.length body + List.length headers * 64 in
  {
    ResponseCache.code = code;
    headers;
    body;
    stored_at = now;
    initial_age = 0.0;
    etag;
    last_modified;
    cc;
    vary = vary_snapshot;
    tags;
    size;
    last_access = Atomic.make now;
  }

let ensure_vary content_encoding has_vary headers =
  if content_encoding && not has_vary then
    Headers.set Headers.Vary "Accept-Encoding" headers
  else
    headers

let ensure_date headers now =
  if Headers.(get Date headers) = None then
    Headers.set Headers.Date (Util.date_of_epoch now) headers
  else
    headers

let ensure_cache_control headers cc policy =
  match policy with
  | Override { public; ttl; _ } ->
     let cc = if public then { cc with CacheControl.public = true; private_ = false }
              else { cc with public = false; private_ = true }
     in
     let cc = match ttl with
       | Some t -> { cc with CacheControl.max_age = Some (int_of_float t) }
       | None -> cc
     in
     Headers.set Headers.Cache_Control (CacheControl.to_string cc)
       headers
  | _ ->
     if Headers.(get Cache_Control headers) = None then
       Headers.set Headers.Cache_Control (CacheControl.to_string cc) headers
     else
       headers

let ensure_etag headers body =
  if Headers.get Headers.ETag headers = None then
    let etag = ETag.of_string body in
    Headers.set Headers.ETag (ETag.to_string etag) headers, Some etag
  else
    let etag_str = match Headers.get Headers.ETag headers with
      | Some s -> s
      | None -> ""
    in
    let etag = ETag.parse etag_str in
    headers, etag

(* --- Main filter --- *)

let rec filter
    ?cache
    ?policy
    ?rules
    ?(ignore_cookies = false)
    ?(honor_request_cc = true)
    ?(cache_streams_up_to = 0)
    () : Input.t Route.Filter.t =

  let cache = match cache with Some c -> c | None -> ResponseCache.create () in

  fun (req : Input.t Request.t) ->
    let now = Unix.gettimeofday () in
    let meth = Request.meth req in
    let headers = Request.headers req in

    (* Only GET and HEAD *)
    if meth <> Method.GET && meth <> Method.HEAD then
      (req, fun r -> r)
    else

    (* Resolve policy *)
    let policy' = resolve_policy rules policy req in
    match policy' with
    | Bypass ->
       (* No caching at all *)
       let resp_transform r =
         let headers = r.Response.headers in
         let headers = Headers.set Headers.Cache_Control "no-store" headers in
         let headers = Headers.set Headers.X_Cache "MISS, bypassed" headers in
         { r with Response.headers = headers }
       in
       (req, resp_transform)
    | _ ->

    (* Check request bypass conditions *)
    let should_bypass =
      (not ignore_cookies) &&
      (List.exists (fun (k, _) -> Headers.eq k Headers.Cookie) headers)
    in
    let should_bypass =
      should_bypass ||
      (Headers.(get Authorization headers) <> None)
    in
    let should_bypass =
      should_bypass ||
      (Headers.(get Range headers) <> None)
    in
    let should_bypass =
      should_bypass ||
      (honor_request_cc &&
       (match Headers.(get Cache_Control headers) with
        | Some cc_str ->
           let cc' = CacheControl.parse cc_str in
           cc'.CacheControl.no_cache || cc'.CacheControl.no_store
        | None -> false))
    in

    if should_bypass then
      let resp_transform r =
        let headers = r.Response.headers in
        let headers = Headers.set Headers.Cache_Control "private, no-cache" headers in
        let headers = Headers.set Headers.Age "0" headers in
        let headers = Headers.(set X_Cache "MISS, bypassed" headers) in
        { r with Response.headers = headers }
      in
      (req, resp_transform)
    else

    (* Try cache lookup *)
    let host = Request.host req in
    let path = Request.path req in
    let key = ResponseCache.make_key ~host path in
    match ResponseCache.find cache key ~req_headers:headers with
    | `Fresh entry ->
       (* Cache HIT - fresh entry *)
       let resp = build_hit_response req entry in
       raise (Route.Filter.Reply resp)
    | `Stale entry ->
       (* Stale entry - revalidate *)
       on_stale cache key entry req policy' now cache_streams_up_to
    | `Miss ->
       on_miss cache key req policy' now ignore_cookies cache_streams_up_to

(* Build a HIT response from a cache entry *)
and build_hit_response req (entry : ResponseCache.entry) =
  (* Evaluate conditions *)
  let body = entry.ResponseCache.body in
  let code = entry.ResponseCache.code in
  let headers = entry.ResponseCache.headers in
  let now = Unix.gettimeofday () in

  (* Check conditional headers on fresh hit (RFC 9111 §4.3.1) *)
  let req_headers = Request.headers req in
  let meth = Request.meth req in
  let age = int_of_float (now -. entry.ResponseCache.stored_at +. entry.ResponseCache.initial_age) in
  let age_str = string_of_int (max 0 age) in
  match ETag.evaluate ~meth ~req_headers
    ~etag:entry.ResponseCache.etag
    ~last_modified:entry.ResponseCache.last_modified
    ~exists:true
  with
  | ETag.Not_modified ->
     let r_headers = headers in
     let r_headers = Headers.set Headers.Age age_str r_headers in
     let r_headers = Headers.set Headers.X_Cache "HIT" r_headers in
     let freshness =
       CacheControl.freshness_lifetime ~shared:true entry.ResponseCache.cc
         ~headers:entry.ResponseCache.headers
     in
     let remaining_ttl = match freshness with
       | Some f -> max 0 (int_of_float (f -. float age))
       | None -> 0
     in
     let r_headers =
       Headers.set Headers.Cache_Status
         (Printf.sprintf "hit; ttl=%d" remaining_ttl) r_headers
     in
     let r_headers = Headers.set Headers.Content_Length "0" r_headers in
     Response.make_void ~headers:r_headers ~code:not_modified ()
  | ETag.Precondition_failed ->
     Response.make_raw ~headers ~code:precondition_failed "precondition failed\n"
  | ETag.Proceed ->
     (* Build response with cache headers *)
     let headers = Headers.set Headers.Age age_str headers in
     let headers = Headers.set Headers.X_Cache "HIT" headers in
     let freshness =
       let cc = entry.ResponseCache.cc in
       let headers = entry.ResponseCache.headers in
       CacheControl.freshness_lifetime ~shared:true cc ~headers
     in
     let remaining_ttl = match freshness with
       | Some f -> max 0 (int_of_float (f -. float age))
       | None -> 0
     in
     let headers =
       Headers.set Headers.Cache_Status
         (Printf.sprintf "hit; ttl=%d" remaining_ttl) headers
     in
     let headers = Headers.set Headers.Content_Length (string_of_int (String.length body)) headers in

     if body = "" then
       Response.make_void ~headers ~code ()
     else if code = not_modified then
       Response.make_void ~headers ~code ()
     else
       Response.make_raw ~headers ~code body

(* Handle a stale entry - revalidate with handler *)
and on_stale cache key (entry : ResponseCache.entry) req policy _now cache_streams_up_to =
  let headers = Request.headers req in

  (* Add conditional headers based on cached entry *)
  let headers =
    match entry.ResponseCache.etag with
    | Some etag ->
       Headers.set Headers.If_None_Match (ETag.to_string etag) headers
    | None ->
       match entry.ResponseCache.last_modified with
       | Some lm ->
          Headers.set Headers.If_Modified_Since (Util.date_of_epoch lm) headers
       | None -> headers
  in
  let req = Request.update_headers (fun _ -> headers) req in

  let resp_transform r =
    let code = r.Response.code in
    let r_headers = r.Response.headers in

    if code = not_modified then
      (* 304: serve cached body, extend freshness *)
      let body = entry.ResponseCache.body in
      let now = Unix.gettimeofday () in
      (* Extend the entry's TTL by updating stored_at *)
      let updated_entry = { entry with ResponseCache.stored_at = now } in
      ResponseCache.add cache key updated_entry;
      let age = int_of_float (now -. entry.ResponseCache.stored_at +. entry.ResponseCache.initial_age) in
      let age_str = string_of_int (max 0 age) in
      let headers =
        Headers.set Headers.Age age_str r_headers
      in
      let headers = Headers.set Headers.X_Cache "HIT, revalidated" headers in
      let headers = Headers.set Headers.Content_Length (string_of_int (String.length body)) headers in
      if body = "" then
        Response.make_void ~headers ~code ()
      else if code = not_modified then
        Response.make_void ~headers ~code ()
      else
        Response.make_raw ~headers ~code body
    else
      (* Not 304: store the new response *)
      let now = Unix.gettimeofday () in
      let r = store_response cache key req r policy now cache_streams_up_to in
      let headers = Headers.set Headers.X_Cache "MISS, revalidated" r.Response.headers in
      { r with Response.headers = headers }
  in
  (req, resp_transform)

(* Handle a cache MISS *)
and on_miss cache key req policy now _ignore_cookies cache_streams_up_to =
  let resp_transform r =
    let code = r.Response.code in

    (* Check if storable *)
    if not (is_cacheable_code (code :> int)) then
      let headers = Headers.set Headers.X_Cache "MISS, uncacheable" r.Response.headers in
      { r with Response.headers = headers }
    else
      store_response cache key req r policy now cache_streams_up_to
  in
  (req, resp_transform)

and store_response cache key (req : Input.t Request.t) (r : Response.t) policy now cache_streams_up_to : Response.t =
  let code = r.Response.code in
  let headers = r.Response.headers in
  let body = r.Response.body in
  let post = r.Response.post in

  (* Check for Set-Cookie *)
  if has_set_cookie headers then
    let headers = Headers.set Headers.X_Cache "MISS, has Set-Cookie" headers in
    { r with Response.headers = headers }
  else

  (* Check Vary: * → not cacheable *)
  begin match Headers.get Headers.Vary headers with
  | Some "*" ->
     let headers = Headers.set Headers.X_Cache "MISS, Vary: *" headers in
     { r with Response.headers = headers }
  | _ ->
     let vary_headers =
       match Headers.get Headers.Vary headers with
       | None -> []
       | Some v ->
          let names = String.split_on_char ',' v in
          let names = List.filter (fun s -> String.trim s <> "") names in
          List.map (fun name ->
              let name = String.trim name in
              try
                let input = Input.of_string (name ^ ":") in
                Headers_.parse input
              with _ ->
                (* Unknown header in Vary - don't cache *)
                raise Exit
            ) names
     in
     let content_encoding = Headers.get Headers.Content_Encoding headers <> None in
     let has_vary = Headers.get Headers.Vary headers <> None in
     let headers = ensure_vary content_encoding has_vary headers in
     let headers = ensure_date headers now in
     let headers = ensure_cache_control headers { CacheControl.empty with CacheControl.max_age = Some 3600 } policy in

     (* Handle body *)
     begin match body with
     | Response.String s ->
        let headers, etag = ensure_etag headers s in
        let cc = CacheControl.of_headers headers in
        let vary_snapshot = get_vary_snapshot vary_headers (Request.headers req) in
        let tags = match policy with Override { tags; _ } -> tags | _ -> [] in
        let entry =
          make_cache_entry ~code ~headers ~body:s ~cc ~etag
            ~last_modified:(parse_last_modified headers) ~vary_snapshot ~tags ~now
        in
        ResponseCache.add cache key ~tags entry;
        let headers = Headers.set Headers.X_Cache "MISS, stored" headers in
        let headers = Headers.set Headers.Age "0" headers in
        { r with Response.headers; body = Response.String s }

     | Response.Stream { inp; synch; size; close } ->
        let tap = make_tap cache_streams_up_to in
        let hasher_feed, hasher_result = ETag.hasher () in
        let tapped_inp =
          Input.make
            ~bs:(Bytes.create 4096)
            ~close:(fun _ -> close inp; post ())
            ~consume:(fun self n ->
                self.off <- self.off + n;
                self.len <- self.len - n)
            ~fill:(fun self ->
                if self.len <= 0 then begin
                  self.off <- 0;
                  inp.fill_buf ();
                  self.len <- inp.len;
                  if self.len > 0 then begin
                    let data = Bytes.sub_string self.bs self.off self.len in
                    tap_write tap data 0 self.len;
                    hasher_feed data
                  end
                end)
            ()
        in
        let stream_response =
          { r with
            Response.body = Response.Stream { inp = tapped_inp; synch; size; close };
            Response.post = (fun () -> ());
            Response.headers = Headers.set Headers.X_Cache "MISS, streaming" headers
          }
        in
        let original_close = close in
        let close' inp =
          original_close inp;
          match tap_result tap with
          | Some body ->
             let etag = hasher_result () in
             let cc = CacheControl.of_headers headers in
             let vary_snapshot = get_vary_snapshot vary_headers (Request.headers req) in
             let tags = match policy with Override { tags; _ } -> tags | _ -> [] in
             let entry =
               make_cache_entry ~code ~headers ~body ~cc ~etag:(Some etag)
                 ~last_modified:(parse_last_modified headers) ~vary_snapshot ~tags ~now
             in
             ResponseCache.add cache key ~tags entry
          | None -> ()
        in
        { stream_response with
          Response.body = Response.Stream { inp = tapped_inp; synch; size; close = close' } }

     | Response.File _ | Response.Void ->
        let headers = Headers.set Headers.X_Cache "MISS, not cached (file/void)" headers in
        { r with Response.headers }
     end
  end

and parse_last_modified headers =
  match Headers.get Headers.Last_Modified headers with
  | Some s ->
     (try Some (Util.date_to_epoch s) with _ -> None)
  | None -> None

(* --- Invalidating filter --- *)

let invalidating ?cache ?(tags = []) () : Input.t Route.Filter.t =
  let cache = match cache with Some c -> c | None -> ResponseCache.create () in
  fun (req : Input.t Request.t) ->
    let host = Request.host req in
    let path = Request.path req in
    let key = ResponseCache.make_key ~host path in

    let resp_transform r =
      let code = (r.Response.code :> int) in
      if code >= 200 && code < 400 then begin
        ResponseCache.invalidate_url cache key;
        List.iter (fun tag ->
            ignore (ResponseCache.invalidate_tag cache tag)
          ) tags
      end;
      r
    in
    (req, resp_transform)