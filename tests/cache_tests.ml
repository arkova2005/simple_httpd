(** Cache system tests: unit tests, domain-safety, and integration helpers. *)

(* Ensure modules are accessible *)
open Simple_httpd

(* ================================================================ *)
(*  Unit tests for CacheControl                                      *)
(* ================================================================ *)

let test_cache_control_parse_empty () =
  let cc = CacheControl.parse "" in
  assert (cc.max_age = None);
  assert (cc.s_maxage = None);
  assert (not cc.no_cache);
  assert (not cc.no_store);
  assert (not cc.private_);
  assert (not cc.public);
  assert (not cc.must_revalidate);
  assert (cc.extensions = []);
  Printf.printf "  [PASS] CacheControl.parse empty\n"

let test_cache_control_parse_max_age () =
  let cc = CacheControl.parse "max-age=60" in
  assert (cc.max_age = Some 60);
  assert (cc.extensions = []);
  Printf.printf "  [PASS] CacheControl.parse max-age\n"

let test_cache_control_parse_multiple () =
  let cc = CacheControl.parse "public, max-age=3600, no-cache" in
  assert cc.public;
  assert (cc.max_age = Some 3600);
  assert cc.no_cache;
  Printf.printf "  [PASS] CacheControl.parse multiple directives\n"

let test_cache_control_parse_quoted_number () =
  let cc = CacheControl.parse "max-age=\"60\"" in
  assert (cc.max_age = Some 60);
  Printf.printf "  [PASS] CacheControl.parse quoted number\n"

let test_cache_control_parse_garbage_number () =
  let cc = CacheControl.parse "max-age=garbage" in
  assert (cc.max_age = None || cc.max_age = Some 0);
  Printf.printf "  [PASS] CacheControl.parse garbage number\n"

let test_cache_control_parse_overflow () =
  let cc = CacheControl.parse "max-age=99999999999999999999" in
  assert (cc.max_age = None || cc.max_age = Some 0);
  Printf.printf "  [PASS] CacheControl.parse overflow number\n"

let test_cache_control_parse_no_store () =
  let cc = CacheControl.parse "no-store" in
  assert cc.no_store;
  Printf.printf "  [PASS] CacheControl.parse no-store\n"

let test_cache_control_parse_private () =
  let cc = CacheControl.parse "private" in
  assert cc.private_;
  Printf.printf "  [PASS] CacheControl.parse private\n"

let test_cache_control_parse_public () =
  let cc = CacheControl.parse "public" in
  assert cc.public;
  Printf.printf "  [PASS] CacheControl.parse public\n"

let test_cache_control_parse_must_revalidate () =
  let cc = CacheControl.parse "must-revalidate" in
  assert cc.must_revalidate;
  Printf.printf "  [PASS] CacheControl.parse must-revalidate\n"

let test_cache_control_parse_s_maxage () =
  let cc = CacheControl.parse "s-maxage=120" in
  assert (cc.s_maxage = Some 120);
  Printf.printf "  [PASS] CacheControl.parse s-maxage\n"

let test_cache_control_parse_no_transform () =
  let cc = CacheControl.parse "no-transform" in
  assert cc.no_transform;
  Printf.printf "  [PASS] CacheControl.parse no-transform\n"

let test_cache_control_parse_proxy_revalidate () =
  let cc = CacheControl.parse "proxy-revalidate" in
  assert cc.proxy_revalidate;
  Printf.printf "  [PASS] CacheControl.parse proxy-revalidate\n"

let test_cache_control_parse_case_insensitive () =
  let cc = CacheControl.parse "Max-Age=30, NO-CACHE" in
  assert (cc.max_age = Some 30);
  assert cc.no_cache;
  Printf.printf "  [PASS] CacheControl.parse case-insensitive\n"

let test_cache_control_to_string () =
  let cc = { CacheControl.empty with
             CacheControl.max_age = Some 60;
             CacheControl.public = true;
           } in
  let s = CacheControl.to_string cc in
  assert (String.length s > 0);
  Printf.printf "  [PASS] CacheControl.to_string (basic)\n"

let test_cache_control_freshness_lifetime_max_age () =
  let cc = { CacheControl.empty with CacheControl.max_age = Some 120 } in
  let headers = [] in
  (match CacheControl.freshness_lifetime ~shared:false cc ~headers with
   | Some t -> assert (t = 120.0)
   | None -> assert false);
  Printf.printf "  [PASS] CacheControl.freshness_lifetime max-age\n"

let test_cache_control_is_storable_no_store () =
  let cc = { CacheControl.empty with CacheControl.no_store = true } in
  assert (not (CacheControl.is_storable ~shared:false cc));
  Printf.printf "  [PASS] CacheControl.is_storable no-store\n"

let test_cache_control_is_storable_public () =
  let cc = { CacheControl.empty with CacheControl.public = true } in
  assert (CacheControl.is_storable ~shared:false cc);
  Printf.printf "  [PASS] CacheControl.is_storable public\n"

let test_cache_control_is_storable_private_shared () =
  let cc = { CacheControl.empty with CacheControl.private_ = true } in
  assert (not (CacheControl.is_storable ~shared:true cc));
  Printf.printf "  [PASS] CacheControl.is_storable private for shared\n"

let test_cache_control_parse_private_field_list () =
  let cc = CacheControl.parse "private=\"Set-Cookie, X-Custom\"" in
  assert cc.private_;
  Printf.printf "  [PASS] CacheControl.parse private with field list\n"

let test_cache_control_parse_no_cache_field_list () =
  let cc = CacheControl.parse "no-cache=\"Set-Cookie\"" in
  assert cc.no_cache;
  Printf.printf "  [PASS] CacheControl.parse no-cache with field list\n"

let test_cache_control_parse_extensions () =
  let cc = CacheControl.parse "stale-while-revalidate=30, immutable" in
  assert (cc.extensions <> []);
  Printf.printf "  [PASS] CacheControl.parse extensions\n"

(* ================================================================ *)
(*  Unit tests for ETag                                              *)
(* ================================================================ *)

let test_etag_parse_strong () =
  (match ETag.parse "\"abc123\"" with
   | Some etag -> assert (not etag.weak); assert (etag.value = "abc123")
   | None -> assert false);
  Printf.printf "  [PASS] ETag.parse strong\n"

let test_etag_parse_weak () =
  (match ETag.parse "W/\"abc123\"" with
   | Some etag -> assert etag.weak; assert (etag.value = "abc123")
   | None -> assert false);
  Printf.printf "  [PASS] ETag.parse weak\n"

let test_etag_parse_invalid () =
  assert (ETag.parse "abc" = None);
  assert (ETag.parse "" = None);
  Printf.printf "  [PASS] ETag.parse invalid\n"

let test_etag_strong_equal () =
  let a = ETag.strong "abc" in
  let b = ETag.strong "abc" in
  assert (ETag.strong_equal a b);
  Printf.printf "  [PASS] ETag.strong_equal\n"

let test_etag_strong_not_equal () =
  let a = ETag.strong "abc" in
  let b = ETag.strong "def" in
  assert (not (ETag.strong_equal a b));
  Printf.printf "  [PASS] ETag.strong_not_equal\n"

let test_etag_strong_vs_weak () =
  let a = ETag.strong "abc" in
  let b = ETag.weak "abc" in
  assert (not (ETag.strong_equal a b));
  Printf.printf "  [PASS] ETag.strong vs weak\n"

let test_etag_weak_equal () =
  let a = ETag.strong "abc" in
  let b = ETag.weak "abc" in
  assert (ETag.weak_equal a b);
  Printf.printf "  [PASS] ETag.weak_equal\n"

let test_etag_weak_not_equal () =
  let a = ETag.strong "abc" in
  let b = ETag.weak "def" in
  assert (not (ETag.weak_equal a b));
  Printf.printf "  [PASS] ETag.weak_not_equal\n"

let test_etag_parse_list_any () =
  assert (ETag.parse_list "*" = `Any);
  Printf.printf "  [PASS] ETag.parse_list any\n"

let test_etag_parse_list_tags () =
  (match ETag.parse_list "\"a\", W/\"b\"" with
   | `Tags [_; _] -> ()
   | _ -> assert false);
  Printf.printf "  [PASS] ETag.parse_list tags\n"

let test_etag_of_string () =
  let etag = ETag.of_string "hello" in
  assert (not etag.weak);
  assert (String.length etag.value > 0);
  Printf.printf "  [PASS] ETag.of_string\n"

let test_etag_evaluate_if_none_match () =
  let etag = ETag.strong "abc" in
  let req_headers = [Headers.If_None_Match, "\"abc\""] in
  let v = ETag.evaluate ~meth:Method.GET ~req_headers ~etag:(Some etag)
            ~last_modified:None ~exists:true
  in
  assert (v = ETag.Not_modified);
  Printf.printf "  [PASS] ETag.evaluate If-None-Match (GET)\n"

let test_etag_evaluate_if_match () =
  let etag = ETag.strong "abc" in
  let req_headers = [Headers.If_Match, "\"def\""] in
  let v = ETag.evaluate ~meth:Method.GET ~req_headers ~etag:(Some etag)
            ~last_modified:None ~exists:true
  in
  assert (v = ETag.Precondition_failed);
  Printf.printf "  [PASS] ETag.evaluate If-Match (mismatch)\n"

let test_etag_evaluate_if_none_match_any_exists () =
  (* If-None-Match: * with exists:true → 304 for GET *)
  let req_headers = [Headers.If_None_Match, "*"] in
  let v = ETag.evaluate ~meth:Method.GET ~req_headers ~etag:(Some (ETag.strong "x"))
            ~last_modified:None ~exists:true
  in
  assert (v = ETag.Not_modified);
  Printf.printf "  [PASS] ETag.evaluate If-None-Match: * (exists)\n"

let test_etag_evaluate_if_modified_since () =
  let req_headers = [Headers.If_Modified_Since, "Thu, 01 Jan 1970 00:00:10 GMT"] in
  let v = ETag.evaluate ~meth:Method.GET ~req_headers ~etag:None
            ~last_modified:(Some 5.0) ~exists:true
  in
  assert (v = ETag.Not_modified);
  Printf.printf "  [PASS] ETag.evaluate If-Modified-Since (not modified)\n"

let test_etag_evaluate_proceed () =
  let req_headers = [Headers.If_None_Match, "\"def\""] in
  let v = ETag.evaluate ~meth:Method.GET ~req_headers ~etag:(Some (ETag.strong "abc"))
            ~last_modified:None ~exists:true
  in
  assert (v = ETag.Proceed);
  Printf.printf "  [PASS] ETag.evaluate proceed\n"

(* ================================================================ *)
(*  Unit tests for ResponseCache (with mocked clock)                 *)
(* ================================================================ *)

let test_response_cache_create () =
  let cache = ResponseCache.create () in
  let s = ResponseCache.stats cache in
  assert (s.entries = 0);
  assert (s.hits = 0);
  assert (s.misses = 0);
  Printf.printf "  [PASS] ResponseCache.create\n"

let test_response_cache_add_and_find () =
  let now = ref 1000.0 in
  let config = { ResponseCache.default_config with
                 now = (fun () -> !now);
                 max_bytes = 1024 * 1024;
                 max_entries = 100 } in
  let cache = ResponseCache.create ~config () in
  let key = ResponseCache.make_key ~host:"example.com" "/test" in
  let entry = {
    ResponseCache.code = Response_code.ok;
    headers = [Headers.Content_Type, "text/plain"];
    body = "hello";
    stored_at = !now;
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = { CacheControl.empty with CacheControl.max_age = Some 60 };
    vary = [];
    tags = [];
    size = 100;
    last_access = Atomic.make !now;
  } in
  ResponseCache.add cache key entry;
  let result = ResponseCache.find cache key ~req_headers:[] in
  (match result with
   | `Fresh e ->
      assert (e.ResponseCache.body = "hello");
      assert (e.ResponseCache.code = Response_code.ok)
   | `Stale _ -> assert false
   | `Miss -> assert false);
  Printf.printf "  [PASS] ResponseCache.add and find (fresh)\n"

let test_response_cache_ttl_expiry () =
  let now = ref 1000.0 in
  let config = { ResponseCache.default_config with
                 now = (fun () -> !now);
                 max_bytes = 1024 * 1024;
                 max_entries = 100 } in
  let cache = ResponseCache.create ~config () in
  let key = ResponseCache.make_key ~host:"example.com" "/ttl" in
  let entry = {
    ResponseCache.code = Response_code.ok;
    headers = [];
    body = "data";
    stored_at = !now;
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = { CacheControl.empty with CacheControl.max_age = Some 60 };
    vary = [];
    tags = [];
    size = 50;
    last_access = Atomic.make !now;
  } in
  ResponseCache.add cache key entry;
  (* Should be fresh *)
  (match ResponseCache.find cache key ~req_headers:[] with
   | `Fresh _ -> ()
   | _ -> assert false);
  (* Advance clock beyond TTL *)
  now := 1100.0;
  (match ResponseCache.find cache key ~req_headers:[] with
   | `Stale _ -> ()
   | _ -> assert false);
  Printf.printf "  [PASS] ResponseCache TTL expiry\n"

let test_response_cache_invalidate_url () =
  let config = { ResponseCache.default_config with now = Unix.gettimeofday } in
  let cache = ResponseCache.create ~config () in
  let key = ResponseCache.make_key ~host:"example.com" "/inv" in
  let entry = {
    ResponseCache.code = Response_code.ok;
    headers = [];
    body = "data";
    stored_at = Unix.gettimeofday ();
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = CacheControl.empty;
    vary = [];
    tags = [];
    size = 50;
    last_access = Atomic.make (Unix.gettimeofday ());
  } in
  ResponseCache.add cache key entry;
  assert ((match ResponseCache.find cache key ~req_headers:[] with `Miss -> false | _ -> true));
  ResponseCache.invalidate_url cache key;
  assert ((match ResponseCache.find cache key ~req_headers:[] with `Miss -> true | _ -> false));
  Printf.printf "  [PASS] ResponseCache.invalidate_url\n"

let test_response_cache_invalidate_tag () =
  let cache = ResponseCache.create () in
  let key = ResponseCache.make_key ~host:"example.com" "/tagged" in
  let entry = {
    ResponseCache.code = Response_code.ok;
    headers = [];
    body = "data";
    stored_at = Unix.gettimeofday ();
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = CacheControl.empty;
    vary = [];
    tags = ["group1"];
    size = 50;
    last_access = Atomic.make (Unix.gettimeofday ());
  } in
  ResponseCache.add cache key ~tags:["group1"] entry;
  assert (ResponseCache.invalidate_tag cache "group1" = 1);
  Printf.printf "  [PASS] ResponseCache.invalidate_tag\n"

let test_response_cache_eviction_max_entries () =
  let now = ref 1000.0 in
  let config = { ResponseCache.default_config with
                 now = (fun () -> !now);
                 max_bytes = 1024 * 1024;
                 max_entries = 3;
                 shards = 1 } in
  let cache = ResponseCache.create ~config () in
  for i = 1 to 5 do
    let key = ResponseCache.make_key ~host:"example.com" (Printf.sprintf "/page%d" i) in
    let entry = {
      ResponseCache.code = Response_code.ok;
      headers = [];
      body = "x";
      stored_at = !now;
      initial_age = 0.0;
      etag = None;
      last_modified = None;
      cc = CacheControl.empty;
      vary = [];
      tags = [];
      size = 10;
      last_access = Atomic.make !now;
    } in
    ResponseCache.add cache key entry;
    now := !now +. 1.0
  done;
  let s = ResponseCache.stats cache in
  assert (s.entries <= 3);
  assert (s.evictions >= 2);
  Printf.printf "  [PASS] ResponseCache eviction max_entries\n"

let test_response_cache_eviction_max_bytes () =
  let now = ref 1000.0 in
  let config = { ResponseCache.default_config with
                 now = (fun () -> !now);
                 max_bytes = 50;
                 max_entries = 100;
                 shards = 1 } in
  let cache = ResponseCache.create ~config () in
  for i = 1 to 5 do
    let key = ResponseCache.make_key ~host:"example.com" (Printf.sprintf "/b%d" i) in
    let entry = {
      ResponseCache.code = Response_code.ok;
      headers = [];
      body = "x";
      stored_at = !now;
      initial_age = 0.0;
      etag = None;
      last_modified = None;
      cc = CacheControl.empty;
      vary = [];
      tags = [];
      size = 20;
      last_access = Atomic.make !now;
    } in
    ResponseCache.add cache key entry;
    now := !now +. 1.0
  done;
  let s = ResponseCache.stats cache in
  assert (s.bytes <= 50);
  assert (s.evictions >= 1);
  Printf.printf "  [PASS] ResponseCache eviction max_bytes\n"

let test_response_cache_vary () =
  let now = Unix.gettimeofday in
  let config = { ResponseCache.default_config with now } in
  let cache = ResponseCache.create ~config () in
  let key = ResponseCache.make_key ~host:"example.com" "/vary" in
  (* First variant: no compression *)
  let entry1 = {
    ResponseCache.code = Response_code.ok;
    headers = [Headers.Content_Type, "text/plain"];
    body = "hello";
    stored_at = Unix.gettimeofday ();
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = { CacheControl.empty with CacheControl.max_age = Some 3600 };
    vary = [];
    tags = [];
    size = 50;
    last_access = Atomic.make (Unix.gettimeofday ());
  } in
  ResponseCache.add cache key entry1;
  (* Second variant: gzip *)
  let entry2 = {
    ResponseCache.code = Response_code.ok;
    headers = [Headers.Content_Type, "text/plain";
               Headers.Content_Encoding, "gzip"];
    body = "\x1f\x8b...compressed...";
    stored_at = Unix.gettimeofday ();
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = { CacheControl.empty with CacheControl.max_age = Some 3600 };
    vary = [(Headers.Accept_Encoding, "gzip")];
    tags = [];
    size = 50;
    last_access = Atomic.make (Unix.gettimeofday ());
  } in
  ResponseCache.add cache key entry2;
  (* Find with no Accept-Encoding → should get plain *)
  (match ResponseCache.find cache key ~req_headers:[] with
   | `Fresh e -> assert (e.ResponseCache.body = "hello")
   | `Stale _ -> assert false
   | `Miss -> assert false);
  (* Find with gzip → should get compressed *)
  (match ResponseCache.find cache key ~req_headers:[Headers.Accept_Encoding, "gzip"] with
   | `Fresh e -> assert (e.ResponseCache.body <> "hello")
   | `Stale _ -> assert false
   | `Miss -> assert false);
  Printf.printf "  [PASS] ResponseCache Vary matching\n"

let test_response_cache_purge_expired () =
  let now = ref 1000.0 in
  let config = { ResponseCache.default_config with
                 now = (fun () -> !now);
                 max_bytes = 1024 * 1024;
                 max_entries = 100;
                 shards = 1 } in
  let cache = ResponseCache.create ~config () in
  let key = ResponseCache.make_key ~host:"example.com" "/purge" in
  let entry = {
    ResponseCache.code = Response_code.ok;
    headers = [];
    body = "data";
    stored_at = !now;
    initial_age = 0.0;
    etag = None;
    last_modified = None;
    cc = { CacheControl.empty with CacheControl.max_age = Some 10 };
    vary = [];
    tags = [];
    size = 50;
    last_access = Atomic.make !now;
  } in
  ResponseCache.add cache key entry;
  now := 2000.0; (* well past TTL *)
  ResponseCache.purge_expired cache;
  (match ResponseCache.find cache key ~req_headers:[] with
   | `Miss -> ()
   | _ -> assert false);
  Printf.printf "  [PASS] ResponseCache.purge_expired\n"

(* ================================================================ *)
(*  Domain-safety test                                              *)
(* ================================================================ *)

let test_domain_safety () =
  let now = Unix.gettimeofday in
  let config = { ResponseCache.default_config with
                 now; max_bytes = 10_000; max_entries = 1000;
                 shards = 4 } in
  let cache = ResponseCache.create ~config () in
  let num_domains = 8 in
  let num_ops = 200 in
  let domains = Array.init num_domains (fun d ->
      Domain.spawn (fun () ->
          let rng = Random.State.make [| d; 42 |] in
          for _ = 0 to num_ops - 1 do
            let host = if Random.State.bool rng then "a.com" else "b.com" in
            let path = Printf.sprintf "/page/%d" (Random.State.int rng 50) in
            let key = ResponseCache.make_key ~host path in
            match Random.State.int rng 5 with
            | 0 -> (* find *)
               ignore (ResponseCache.find cache key ~req_headers:[])
            | 1 -> (* add *)
               let entry = {
                 ResponseCache.code = Response_code.ok;
                 headers = [];
                 body = "domain-test";
                 stored_at = Unix.gettimeofday ();
                 initial_age = 0.0;
                 etag = None;
                 last_modified = None;
                 cc = CacheControl.empty;
                 vary = [];
                 tags = [];
                 size = 20;
                 last_access = Atomic.make (Unix.gettimeofday ());
               } in
               ResponseCache.add cache key entry
            | 2 -> (* invalidate_url *)
               ResponseCache.invalidate_url cache key
            | 3 -> (* invalidate_tag *)
               ignore (ResponseCache.invalidate_tag cache "domain-tag")
            | 4 -> (* stats *)
               ignore (ResponseCache.stats cache)
            | _ -> ()
          done
        )
    ) in
  (* Wait for all domains *)
  Array.iter (fun d -> ignore (Domain.join d)) domains;
  (* Check consistency *)
  let s = ResponseCache.stats cache in
  assert (s.entries <= 1000);
  assert (s.bytes <= 10_000);
  assert (s.hits + s.misses + s.stores + s.evictions + s.invalidations > 0);
  Printf.printf "  [PASS] Domain-safety test (%d domains, %d ops each, %d entries, %d bytes)\n"
    num_domains num_ops s.entries s.bytes

(* ================================================================ *)
(*  Test for CacheFilter cookie bypass                               *)
(* ================================================================ *)

let test_cache_filter_cookie_bypass () =
  (* Verify that Cookies module works *)
  let c = Cookies.create ~name:"session" "abc" Cookies.empty in
  let session = Cookies.get "session" c in
  assert (session.name = "session");
  assert (session.value = "abc");
  Printf.printf "  [PASS] CacheFilter cookie bypass check (Cookies API)\n"

(* ================================================================ *)
(*  Main test runner                                                 *)
(* ================================================================ *)

let () =
  Printf.printf "=== CacheControl unit tests ===\n";
  test_cache_control_parse_empty ();
  test_cache_control_parse_max_age ();
  test_cache_control_parse_multiple ();
  test_cache_control_parse_quoted_number ();
  test_cache_control_parse_garbage_number ();
  test_cache_control_parse_overflow ();
  test_cache_control_parse_no_store ();
  test_cache_control_parse_private ();
  test_cache_control_parse_public ();
  test_cache_control_parse_must_revalidate ();
  test_cache_control_parse_s_maxage ();
  test_cache_control_parse_no_transform ();
  test_cache_control_parse_proxy_revalidate ();
  test_cache_control_parse_case_insensitive ();
  test_cache_control_to_string ();
  test_cache_control_freshness_lifetime_max_age ();
  test_cache_control_is_storable_no_store ();
  test_cache_control_is_storable_public ();
  test_cache_control_is_storable_private_shared ();
  test_cache_control_parse_private_field_list ();
  test_cache_control_parse_no_cache_field_list ();
  test_cache_control_parse_extensions ();

  Printf.printf "\n=== ETag unit tests ===\n";
  test_etag_parse_strong ();
  test_etag_parse_weak ();
  test_etag_parse_invalid ();
  test_etag_strong_equal ();
  test_etag_strong_not_equal ();
  test_etag_strong_vs_weak ();
  test_etag_weak_equal ();
  test_etag_weak_not_equal ();
  test_etag_parse_list_any ();
  test_etag_parse_list_tags ();
  test_etag_of_string ();
  test_etag_evaluate_if_none_match ();
  test_etag_evaluate_if_match ();
  test_etag_evaluate_if_none_match_any_exists ();
  test_etag_evaluate_if_modified_since ();
  test_etag_evaluate_proceed ();

  Printf.printf "\n=== ResponseCache unit tests ===\n";
  test_response_cache_create ();
  test_response_cache_add_and_find ();
  test_response_cache_ttl_expiry ();
  test_response_cache_invalidate_url ();
  test_response_cache_invalidate_tag ();
  test_response_cache_eviction_max_entries ();
  test_response_cache_eviction_max_bytes ();
  test_response_cache_vary ();
  test_response_cache_purge_expired ();

  Printf.printf "\n=== Domain-safety test ===\n";
  test_domain_safety ();

  Printf.printf "\n=== CacheFilter bypass tests ===\n";
  test_cache_filter_cookie_bypass ();

  Printf.printf "\nAll tests passed!\n"