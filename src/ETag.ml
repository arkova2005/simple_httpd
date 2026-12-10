(** {1 ETag header handling} *)

type t = {
  weak : bool;
  value : string;
}

let strong value = { weak = false; value }
let weak value = { weak = true; value }

(* --- Parsing --- *)

let parse s =
  let len = String.length s in
  if len < 2 then None
  else if len >= 3 && String.sub s 0 2 = "W/" then
    let inner = String.sub s 2 (len - 2) in
    let inner_len = String.length inner in
    if inner_len >= 2 && inner.[0] = '"' && inner.[inner_len - 1] = '"' then
      Some { weak = true; value = String.sub inner 1 (inner_len - 2) }
    else
      None
  else if s.[0] = '"' && s.[len - 1] = '"' then
    Some { weak = false; value = String.sub s 1 (len - 2) }
  else
    None

let parse_list s =
  let s = String.trim s in
  if s = "*" then `Any
  else
    let tags =
      List.filter_map (fun piece ->
          let piece = String.trim piece in
          if piece = "" then None
          else parse piece
        ) (String.split_on_char ',' s)
    in
    `Tags tags

(* --- Serialization --- *)

let to_string t =
  if t.weak then Printf.sprintf "W/\"%s\"" t.value
  else Printf.sprintf "\"%s\"" t.value

(* --- Comparison --- *)

let strong_equal a b =
  not a.weak && not b.weak && a.value = b.value

let weak_equal a b =
  a.value = b.value

(* --- Hashing --- *)

type algo = MD5 | SHA1 | SHA256

let hex_of_raw raw =
  let len = String.length raw in
  let buf = Bytes.create (len * 2) in
  for i = 0 to len - 1 do
    let c = Char.code raw.[i] in
    let hi = c lsr 4 in
    let lo = c land 0xf in
    Bytes.set buf (i * 2) "0123456789abcdef".[hi];
    Bytes.set buf (i * 2 + 1) "0123456789abcdef".[lo]
  done;
  Bytes.unsafe_to_string buf

let of_string ?(algo = SHA256) ?(weak = false) s =
  let hash =
    match algo with
    | MD5 ->
       let open Digestif.MD5 in
       to_raw_string (digest_string s)
    | SHA1 ->
       let open Digestif.SHA1 in
       to_raw_string (digest_string s)
    | SHA256 ->
       let open Digestif.SHA256 in
       to_raw_string (digest_string s)
  in
  { weak; value = hex_of_raw hash }

let hasher ?(algo = SHA256) () =
  let open Digestif in
  match algo with
  | MD5 ->
     let ctx = ref (MD5.init ()) in
     ((fun s -> ctx := MD5.feed_string !ctx s),
      (fun () ->
         let d = MD5.get !ctx in
         { weak = false; value = hex_of_raw (MD5.to_raw_string d) }))
  | SHA1 ->
     let ctx = ref (SHA1.init ()) in
     ((fun s -> ctx := SHA1.feed_string !ctx s),
      (fun () ->
         let d = SHA1.get !ctx in
         { weak = false; value = hex_of_raw (SHA1.to_raw_string d) }))
  | SHA256 ->
     let ctx = ref (SHA256.init ()) in
     ((fun s -> ctx := SHA256.feed_string !ctx s),
      (fun () ->
         let d = SHA256.get !ctx in
         { weak = false; value = hex_of_raw (SHA256.to_raw_string d) }))

(* --- Conditional request evaluation (RFC 9110 §13.2.2) --- *)

type verdict = Proceed | Not_modified | Precondition_failed

(* Helper: parse If-Modified-Since / If-Unmodified-Since date *)
let parse_ims s =
  try Some (floor (Util.date_to_epoch s))
  with _ -> None

let parse_ius s =
  try Some (floor (Util.date_to_epoch s))
  with _ -> None

let rec evaluate ~meth ~req_headers ~etag ~last_modified ~exists =

  (* 1. If-Match *)
  (match Headers.get Headers.If_Match req_headers with
   | Some v ->
      let must_match = parse_list v in
      let ok = match must_match with
        | `Any -> exists
        | `Tags tags ->
           match etag with
           | Some e -> List.exists (fun t -> strong_equal t e) tags
           | None -> false
      in
      if not ok then Precondition_failed
      else
        (* Continue checking remaining conditions *)
        begin
          (* 2. If-Unmodified-Since *)
          match Headers.get Headers.If_Unmodified_Since req_headers with
          | Some v ->
             (match parse_ius v with
              | Some date ->
                 (match last_modified with
                  | Some lm when lm > date -> Precondition_failed
                  | _ ->
                     (* 3. If-None-Match *)
                     proceed_with_none_match ~meth ~req_headers ~etag ~exists
                       ~last_modified)
              | None ->
                 (* Invalid date — skip this condition *)
                 proceed_with_none_match ~meth ~req_headers ~etag ~exists
                   ~last_modified)
          | None ->
             proceed_with_none_match ~meth ~req_headers ~etag ~exists
               ~last_modified
        end
   | None ->
      (* 2. If-Unmodified-Since *)
      match Headers.get Headers.If_Unmodified_Since req_headers with
      | Some v ->
         (match parse_ius v with
          | Some date ->
             (match last_modified with
              | Some lm when lm > date -> Precondition_failed
              | _ ->
                 proceed_with_none_match ~meth ~req_headers ~etag ~exists
                   ~last_modified)
          | None ->
             proceed_with_none_match ~meth ~req_headers ~etag ~exists
               ~last_modified)
      | None ->
         proceed_with_none_match ~meth ~req_headers ~etag ~exists
           ~last_modified)

and proceed_with_none_match ~meth ~req_headers ~etag ~exists ~last_modified =
  (* 3. If-None-Match *)
  match Headers.get Headers.If_None_Match req_headers with
  | Some v ->
     let match_spec = parse_list v in
     let matched = match match_spec with
       | `Any -> exists
       | `Tags tags ->
          match etag with
          | Some e -> List.exists (fun t -> weak_equal t e) tags
          | None -> false
     in
     if matched then
       match meth with
       | Method.GET | Method.HEAD -> Not_modified
       | _ -> Precondition_failed
     else
       Proceed
  | None ->
     (* 4. If-Modified-Since (only for GET/HEAD, only if no If-None-Match) *)
     (match meth with
      | Method.GET | Method.HEAD ->
         (match Headers.get Headers.If_Modified_Since req_headers with
          | Some v ->
             (match parse_ims v with
              | Some date ->
                 (match last_modified with
                  | Some lm when floor lm <= date -> Not_modified
                  | _ -> Proceed)
              | None -> Proceed)
          | None -> Proceed)
      | _ -> Proceed)
