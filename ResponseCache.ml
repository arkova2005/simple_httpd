(** {1 Response cache} *)

type key = {
  host : string;
  path : string;
}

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

type config = {
  max_bytes : int;
  max_entries : int;
  max_entry_bytes : int;
  shards : int;
  now : unit -> float;
  shared : bool;
}

let default_config = {
  max_bytes = 64 * 1024 * 1024;
  max_entries = 8192;
  max_entry_bytes = 4 * 1024 * 1024;
  shards = 16;
  now = Unix.gettimeofday;
  shared = true;
}

(* --- Key helpers --- *)

let make_key ~host path =
  let path_only, query = Util.split_query path in
  let full_path =
    if query = "" then path_only
    else
      let pairs = Util.parse_query query in
      let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) pairs in
      let sorted_query =
        String.concat "&"
          (List.map (fun (k, v) -> Util.percent_encode k ^ "=" ^ Util.percent_encode v) sorted)
      in
      path_only ^ "?" ^ sorted_query
  in
  { host; path = full_path }

(* --- Vary handling --- *)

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

let vary_matches entry_vary req_headers =
  List.for_all (fun (h, expected) ->
      let actual =
        match Headers.get h req_headers with
        | Some v ->
           if Headers.eq h Headers.Accept_Encoding then
             normalize_accept_encoding v
           else v
        | None -> ""
      in
      expected = actual
    ) entry_vary

(** Check if two Vary specifications are structurally equal.
    Used to determine if a new entry replaces an existing variant. *)
let vary_equal v1 v2 =
  List.length v1 = List.length v2
  && List.for_all (fun (h1, e1) ->
      List.exists (fun (h2, e2) -> Headers.eq h1 h2 && e1 = e2) v2
    ) v1

(* --- Freshness --- *)

let is_fresh entry config =
  match CacheControl.freshness_lifetime ~shared:config.shared entry.cc ~headers:entry.headers with
  | Some lifetime ->
     let age = (config.now () -. entry.stored_at) +. entry.initial_age in
     age < lifetime
  | None -> false

(* --- Glob pattern matching --- *)

let glob_match pattern s =
  let rec loop pi si =
    if pi >= String.length pattern then si >= String.length s
    else if si >= String.length s then
      (* Only '*' can match empty at the end *)
      pi = String.length pattern - 1 && pattern.[pi] = '*'
    else
      let pc = pattern.[pi] in
      let sc = s.[si] in
      if pc = '*' then
        (* '*' matches any sequence: try matching rest of pattern at each position *)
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
      else
        false
  in
  loop 0 0

(* --- Internal state --- *)

module KeyMap = Map.Make(struct
    type t = key
    let compare k1 k2 =
      let c = String.compare k1.host k2.host in
      if c <> 0 then c else String.compare k1.path k2.path
  end)

module TagMap = Map.Make(String)

type shard_state = {
  entries : entry list KeyMap.t;
  tag_idx : key list TagMap.t;
  bytes : int;
}

let empty_shard_state = {
  entries = KeyMap.empty;
  tag_idx = TagMap.empty;
  bytes = 0;
}

type shard = shard_state Atomic.t

type t = {
  shards : shard array;
  config : config;
  hits : int Atomic.t;
  misses : int Atomic.t;
  stores : int Atomic.t;
  evictions : int Atomic.t;
  invalidations : int Atomic.t;
}

(* --- Shard selection --- *)

let shard_of_key t key =
  let h = ref 0 in
  String.iter (fun c -> h := !h * 31 + Char.code c) key.host;
  h := !h * 31 + 0;  (* separator *)
  String.iter (fun c -> h := !h * 31 + Char.code c) key.path;
  let idx = abs !h mod Array.length t.shards in
  t.shards.(idx)

(* --- Entry helpers --- *)

let entry_size e = e.size
  (* Could add overhead for entry record, headers, etc. *)

(* --- Eviction: LRU by last_access --- *)

let find_lru_victim entries =
  let victim_key = ref None in
  let victim_time = ref infinity in
  KeyMap.iter (fun key variants ->
      (* Find the least recently accessed variant for this key *)
      List.iter (fun e ->
          let t = Atomic.get e.last_access in
          if t < !victim_time then (
            victim_time := t;
            victim_key := Some key
          )
        ) variants
    ) entries;
  !victim_key

let evict_one state =
  match find_lru_victim state.entries with
  | None -> state  (* nothing to evict *)
  | Some key ->
     let variants = KeyMap.find key state.entries in
     let freed = List.fold_left (fun acc e -> acc + entry_size e) 0 variants in
     let entries = KeyMap.remove key state.entries in
     (* Remove key from tag index *)
     let tag_idx =
       List.fold_left (fun idx e ->
           List.fold_left (fun idx' tag ->
               match TagMap.find_opt tag idx' with
               | None -> idx'
               | Some keys ->
                  let keys' = List.filter (fun k -> k <> key) keys in
                  if keys' = [] then TagMap.remove tag idx'
                  else TagMap.add tag keys' idx'
             ) idx e.tags
         ) state.tag_idx variants
     in
     { entries; tag_idx; bytes = state.bytes - freed }

let evict_until state config =
  let rec loop state =
    let entry_count = KeyMap.cardinal state.entries in
    if state.bytes <= config.max_bytes && entry_count <= config.max_entries then
      state
    else if entry_count = 0 then
      state
    else
      loop (evict_one state)
  in
  loop state

(* --- Public API --- *)

let create ?config () =
  let config = match config with Some c -> c | None -> default_config in
  let shards = Array.init config.shards (fun _ -> Atomic.make empty_shard_state) in
  { shards; config;
    hits = Atomic.make 0; misses = Atomic.make 0;
    stores = Atomic.make 0; evictions = Atomic.make 0;
    invalidations = Atomic.make 0 }

let find t key ~req_headers =
  let shard = shard_of_key t key in
  let state = Atomic.get shard in
  match KeyMap.find_opt key state.entries with
  | None ->
     Atomic.incr t.misses;
     `Miss
  | Some variants ->
     (* Find the best matching variant: prefer specific Vary over catch-all.
        Variants with non-empty Vary are checked first; then fall back to
        the catch-all (empty Vary) variant. *)
     let rec search_specific = function
       | [] -> None
       | e :: rest ->
          if e.vary <> [] && vary_matches e.vary req_headers then Some e
          else search_specific rest
     in
     let rec search_catchall = function
       | [] -> None
       | e :: rest ->
          if e.vary = [] then Some e
          else search_catchall rest
     in
     match search_specific variants with
     | Some e ->
        Atomic.set e.last_access (t.config.now ());
        if is_fresh e t.config then (
          Atomic.incr t.hits;
          `Fresh e
        ) else (
          Atomic.incr t.hits;
          `Stale e
        )
     | None ->
        match search_catchall variants with
        | Some e ->
           Atomic.set e.last_access (t.config.now ());
           if is_fresh e t.config then (
             Atomic.incr t.hits;
             `Fresh e
           ) else (
             Atomic.incr t.hits;
             `Stale e
           )
        | None ->
           Atomic.incr t.misses;
           `Miss

let add t key ?(tags = []) entry =
  let shard = shard_of_key t key in
  let config = t.config in
  let _ = Util.update_atomic shard (fun state ->

      (* Check max entry size *)
      if entry.size > config.max_entry_bytes then state
      else
        (* Add or replace the entry for this key, matching by Vary *)
        let old_variants = match KeyMap.find_opt key state.entries with
          | Some v -> v
          | None -> []
        in
        (* Replace the variant with matching Vary, or add new *)
        let new_variants =
          let replaced = ref false in
          let variants = List.map (fun e ->
              if vary_equal e.vary entry.vary then (
                replaced := true;
                entry
              ) else e
            ) old_variants
          in
          if !replaced then variants
          else variants @ [entry]
        in
        let entries = KeyMap.add key new_variants state.entries in

        (* Update tag index *)
        let tag_idx =
          List.fold_left (fun idx tag ->
              let keys = match TagMap.find_opt tag idx with
                | Some ks -> if List.mem key ks then ks else ks @ [key]
                | None -> [key]
              in
              TagMap.add tag keys idx
            ) state.tag_idx tags
        in

        (* Calculate bytes delta *)
        let old_size =
          List.fold_left (fun acc e -> acc + entry_size e) 0 old_variants
        in
        let new_size =
          List.fold_left (fun acc e -> acc + entry_size e) 0 new_variants
        in
        let bytes = state.bytes + new_size - old_size in

        let new_state = { entries; tag_idx; bytes } in

        (* Evict if over limits *)
        let evicted_state = evict_until new_state config in
        let evicted_count =
          (KeyMap.cardinal new_state.entries - KeyMap.cardinal evicted_state.entries)
          +
          (if evicted_state.bytes < new_state.bytes then 1 else 0)
        in
        if evicted_count > 0 then
          ignore (Atomic.fetch_and_add t.evictions evicted_count);

        Atomic.incr t.stores;
        evicted_state
    ) in
  ()

let invalidate_url t key =
  let shard = shard_of_key t key in
  let _ = Util.update_atomic shard (fun state ->
      match KeyMap.find_opt key state.entries with
      | None -> state
      | Some variants ->
         let freed = List.fold_left (fun acc e -> acc + entry_size e) 0 variants in
         let entries = KeyMap.remove key state.entries in
         (* Remove key from tag index *)
         let tag_idx =
           List.fold_left (fun idx e ->
               List.fold_left (fun idx' tag ->
                   match TagMap.find_opt tag idx' with
                   | None -> idx'
                   | Some keys ->
                      let keys' = List.filter (fun k -> k <> key) keys in
                      if keys' = [] then TagMap.remove tag idx'
                      else TagMap.add tag keys' idx'
                 ) idx e.tags
             ) state.tag_idx variants
         in
         let bytes = state.bytes - freed in
         Atomic.incr t.invalidations;
         { entries; tag_idx; bytes }
    ) in
  ()

let invalidate_pattern t pattern =
  let count = ref 0 in
  for i = 0 to Array.length t.shards - 1 do
    let _ = Util.update_atomic t.shards.(i) (fun state ->
        let to_remove = ref [] in
        let freed = ref 0 in
        KeyMap.iter (fun key variants ->
            if glob_match pattern key.path then (
              to_remove := key :: !to_remove;
              freed := !freed + List.fold_left (fun acc e -> acc + entry_size e) 0 variants
            )
          ) state.entries;
        let entries = List.fold_left (fun m k -> KeyMap.remove k m) state.entries !to_remove in
        (* Rebuild tag index for removed keys *)
        let removed_set = List.fold_left (fun s k -> KeyMap.add k () s) KeyMap.empty !to_remove in
        let tag_idx =
          TagMap.map (fun keys ->
              List.filter (fun k -> not (KeyMap.mem k removed_set)) keys
            ) state.tag_idx
        in
        (* Remove empty tag entries *)
        let tag_idx = TagMap.filter (fun _ keys -> keys <> []) tag_idx in
        count := !count + List.length !to_remove;
        ignore (Atomic.fetch_and_add t.invalidations (List.length !to_remove));
        { entries; tag_idx; bytes = state.bytes - !freed }
      ) in
    ()
  done;
  !count

let invalidate_tag t tag =
  let count = ref 0 in
  for i = 0 to Array.length t.shards - 1 do
    let _ = Util.update_atomic t.shards.(i) (fun state ->
        match TagMap.find_opt tag state.tag_idx with
        | None -> state
        | Some keys ->
           let freed = ref 0 in
           let entries = List.fold_left (fun m key ->
               match KeyMap.find_opt key m with
               | None -> m
               | Some variants ->
                  freed := !freed + List.fold_left (fun acc e -> acc + entry_size e) 0 variants;
                  KeyMap.remove key m
             ) state.entries keys
           in
           let tag_idx = TagMap.remove tag state.tag_idx in
           count := !count + List.length keys;
           ignore (Atomic.fetch_and_add t.invalidations (List.length keys));
           { entries; tag_idx; bytes = state.bytes - !freed }
      ) in
    ()
  done;
  !count

let clear t =
  for i = 0 to Array.length t.shards - 1 do
    Atomic.set t.shards.(i) empty_shard_state
  done;
  Atomic.set t.hits 0;
  Atomic.set t.misses 0;
  Atomic.set t.stores 0;
  Atomic.set t.evictions 0;
  Atomic.set t.invalidations 0

let purge_expired t =
  for i = 0 to Array.length t.shards - 1 do
    let _ = Util.update_atomic t.shards.(i) (fun state ->
        let now = t.config.now () in
        let entries = ref state.entries in
        let freed = ref 0 in
        let expired_keys = ref [] in

        KeyMap.iter (fun key variants ->
            let fresh = List.filter (fun e ->
                match CacheControl.freshness_lifetime ~shared:t.config.shared e.cc ~headers:e.headers with
                | Some lifetime ->
                   let age = (now -. e.stored_at) +. e.initial_age in
                   age < lifetime
                | None -> false
              ) variants
            in
            let expired_count = List.length variants - List.length fresh in
            if expired_count > 0 then (
              let expired_size =
                List.fold_left (fun acc e -> acc + entry_size e) 0
                  (List.filter (fun e -> not (List.mem e fresh)) variants)
              in
              freed := !freed + expired_size;
              if fresh = [] then (
                entries := KeyMap.remove key !entries;
                expired_keys := key :: !expired_keys
              ) else
                entries := KeyMap.add key fresh !entries
            )
          ) state.entries;

        (* Rebuild tag index for removed keys *)
        let removed_set = List.fold_left (fun s k -> KeyMap.add k () s) KeyMap.empty !expired_keys in
        let tag_idx =
          TagMap.map (fun keys ->
              List.filter (fun k -> not (KeyMap.mem k removed_set)) keys
            ) state.tag_idx
        in
        let tag_idx = TagMap.filter (fun _ keys -> keys <> []) tag_idx in

        { entries = !entries; tag_idx; bytes = state.bytes - !freed }
      ) in
    ()
  done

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

let stats t =
  let entries = ref 0 in
  let bytes = ref 0 in
  for i = 0 to Array.length t.shards - 1 do
    let state = Atomic.get t.shards.(i) in
    entries := !entries + KeyMap.cardinal state.entries;
    bytes := !bytes + state.bytes
  done;
  let hits = Atomic.get t.hits in
  let misses = Atomic.get t.misses in
  let total = hits + misses in
  let hit_rate = if total > 0 then float hits /. float total else 0. in
  { hits; misses;
    stores = Atomic.get t.stores;
    evictions = Atomic.get t.evictions;
    invalidations = Atomic.get t.invalidations;
    entries = !entries;
    bytes = !bytes;
    hit_rate }
