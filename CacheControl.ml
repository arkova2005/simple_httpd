(** {1 Cache-Control header parsing and generation} *)

[@@@alert "-deprecated"]

type t = {
  max_age : int option;
  s_maxage : int option;
  no_cache : bool;
  no_store : bool;
  private_ : bool;
  public : bool;
  must_revalidate : bool;
  proxy_revalidate : bool;
  no_transform : bool;
  extensions : (string * string option) list;
}

let empty = {
  max_age = None;
  s_maxage = None;
  no_cache = false;
  no_store = false;
  private_ = false;
  public = false;
  must_revalidate = false;
  proxy_revalidate = false;
  no_transform = false;
  extensions = [];
}

(* --- Helpers --- *)

let trim s =
  let len = String.length s in
  let i = ref 0 in
  while !i < len && s.[!i] = ' ' do incr i done;
  let j = ref (len - 1) in
  while !j >= !i && s.[!j] = ' ' do decr j done;
  if !i > !j then "" else String.sub s !i (!j - !i + 1)

(* Parse an integer from a string; return None on overflow/garbage *)
let parse_int s =
  let s = trim s in
  (* Remove surrounding quotes if any *)
  let s =
    let len = String.length s in
    if len >= 2 && s.[0] = '"' && s.[len - 1] = '"' then
      String.sub s 1 (len - 2)
    else s
  in
  try
    let n = int_of_string s in
    if n < 0 then None else Some n
  with _ -> None

(* Split a directive value into name and optional argument *)
let parse_directive s =
  let s = trim s in
  match String.index s '=' with
  | i ->
     let name = trim (String.sub s 0 i) in
     let value = trim (String.sub s (i + 1) (String.length s - i - 1)) in
     (String.lowercase_ascii name, Some value)
  | exception Not_found ->
     (String.lowercase_ascii s, None)

(* --- Parser --- *)

let parse s =
  let dirs = String.split_on_char ',' s in
  List.fold_left (fun acc raw ->
      let name, arg = parse_directive raw in
      if name = "" then acc  (* skip empty directives *)
      else match name with
      | "max-age" ->
         let v = match arg with Some s -> parse_int s | None -> None in
         { acc with max_age = v }
      | "s-maxage" ->
         let v = match arg with Some s -> parse_int s | None -> None in
         { acc with s_maxage = v }
      | "no-cache" ->
         { acc with no_cache = true }
      | "no-store" ->
         { acc with no_store = true }
      | "private" ->
         { acc with private_ = true }
      | "public" ->
         { acc with public = true }
      | "must-revalidate" ->
         { acc with must_revalidate = true }
      | "proxy-revalidate" ->
         { acc with proxy_revalidate = true }
      | "no-transform" ->
         { acc with no_transform = true }
      | _ ->
         let ext = (name, arg) in
         { acc with extensions = acc.extensions @ [ext] }
    ) empty dirs

(* --- Serialization --- *)

let to_string t =
  let parts = ref [] in
  let add s = parts := s :: !parts in
  (match t.max_age with None -> () | Some v -> add (Printf.sprintf "max-age=%d" v));
  (match t.s_maxage with None -> () | Some v -> add (Printf.sprintf "s-maxage=%d" v));
  if t.no_cache then add "no-cache";
  if t.no_store then add "no-store";
  if t.private_ then add "private";
  if t.public then add "public";
  if t.must_revalidate then add "must-revalidate";
  if t.proxy_revalidate then add "proxy-revalidate";
  if t.no_transform then add "no-transform";
  List.iter (fun (n, v) ->
      match v with
      | None -> add n
      | Some s -> add (Printf.sprintf "%s=%s" n s)
    ) t.extensions;
  String.concat ", " (List.rev !parts)

(* --- Headers integration --- *)

let of_headers headers =
  let from_cache_control =
    let rec collect acc = function
      | [] -> acc
      | (h, v) :: rest ->
         if h = Headers.Cache_Control then
           collect (v :: acc) rest
         else
           collect acc rest
    in
    match collect [] headers with
    | [] -> empty
    | vs ->
       List.fold_left (fun acc v ->
           let parsed = parse v in
           (* Merge: last-wins for scalar values, union for flags *)
           let choose a b = match a with Some _ -> a | None -> b in
           { max_age = choose parsed.max_age acc.max_age;
             s_maxage = choose parsed.s_maxage acc.s_maxage;
             no_cache = acc.no_cache || parsed.no_cache;
             no_store = acc.no_store || parsed.no_store;
             private_ = acc.private_ || parsed.private_;
             public = acc.public || parsed.public;
             must_revalidate = acc.must_revalidate || parsed.must_revalidate;
             proxy_revalidate = acc.proxy_revalidate || parsed.proxy_revalidate;
             no_transform = acc.no_transform || parsed.no_transform;
             extensions = acc.extensions @ parsed.extensions;
           }
         ) empty vs
  in
  (* Pragma: no-cache — only if no Cache-Control header (RFC 9111 §3.2.2) *)
  let has_cache_control =
    List.exists (fun (h, _) -> h = Headers.Cache_Control) headers
  in
  if not has_cache_control then
    let pragma_no_cache =
      List.exists (fun (h, v) ->
          h = Headers.Pragma && String.lowercase_ascii (trim v) = "no-cache"
        ) headers
    in
    if pragma_no_cache then { from_cache_control with no_cache = true }
    else from_cache_control
  else
    from_cache_control

let set_in t headers =
  let s = to_string t in
  if s = "" then Headers.remove Headers.Cache_Control headers
  else Headers.set Headers.Cache_Control s headers

(* --- Expires sub-module --- *)

module Expires = struct
  let parse s =
    try Some (Util.date_to_epoch (trim s))
    with _ -> None

  let to_string time =
    Util.date_of_epoch time

  let set_in time headers =
    Headers.set Headers.Expires (to_string time) headers
end

(* --- Freshness lifetime (RFC 9111 §4.2.1) --- *)

let freshness_lifetime ~shared (t : t) ~headers =
  (* 1. s-maxage (shared caches only) *)
  if shared then
    match t.s_maxage with
    | Some v -> Some (float v)
    | None ->
       (* 2. max-age *)
       (match t.max_age with
        | Some v -> Some (float v)
        | None ->
           (* 3. Expires − Date *)
           (match Headers.get Headers.Expires headers with
            | Some expires_str ->
               (match Expires.parse expires_str with
                | Some expires ->
                   let date =
                     match Headers.get Headers.Date headers with
                     | Some d -> (try Util.date_to_epoch d with _ -> Unix.gettimeofday ())
                     | None -> Unix.gettimeofday ()
                   in
                   let diff = expires -. date in
                   if diff > 0.0 then Some diff else None
                | None -> None)
            | None ->
               (* 4. Heuristic: 10% of (Date − Last-Modified) *)
               (match Headers.get Headers.Last_Modified headers with
                | Some lm_str ->
                   (match Expires.parse lm_str with
                    | Some lm ->
                       let date =
                         match Headers.get Headers.Date headers with
                         | Some d -> (try Util.date_to_epoch d with _ -> Unix.gettimeofday ())
                         | None -> Unix.gettimeofday ()
                       in
                       let diff = date -. lm in
                       if diff > 0.0 then Some (diff *. 0.1) else None
                    | None -> None)
                | None -> None)))
  else
    (* For non-shared caches, same order minus s-maxage *)
    match t.max_age with
    | Some v -> Some (float v)
    | None ->
       (match Headers.get Headers.Expires headers with
        | Some expires_str ->
           (match Expires.parse expires_str with
            | Some expires ->
               let date =
                 match Headers.get Headers.Date headers with
                 | Some d -> (try Util.date_to_epoch d with _ -> Unix.gettimeofday ())
                 | None -> Unix.gettimeofday ()
               in
               let diff = expires -. date in
               if diff > 0.0 then Some diff else None
            | None -> None)
        | None ->
           (match Headers.get Headers.Last_Modified headers with
            | Some lm_str ->
               (match Expires.parse lm_str with
                | Some lm ->
                   let date =
                     match Headers.get Headers.Date headers with
                     | Some d -> (try Util.date_to_epoch d with _ -> Unix.gettimeofday ())
                     | None -> Unix.gettimeofday ()
                   in
                   let diff = date -. lm in
                   if diff > 0.0 then Some (diff *. 0.1) else None
                | None -> None)
            | None -> None))

(* --- Storability --- *)

let is_storable ~shared (t : t) =
  if t.no_store then false
  else if shared && t.private_ then false
  else true
