(** {1 ETag header handling}

    Implements ETag generation, parsing and conditional request evaluation
    per {{:https://tools.ietf.org/html/rfc9110#section-8.8.3}RFC 9110 §8.8.3}
    and {{:https://tools.ietf.org/html/rfc9110#section-13.2.2}RFC 9110 §13.2.2}. *)

type t = {
  weak : bool;
  value : string;
}
(** An ETag: either strong ([{weak=false; value="..."}]) or
    weak ([{weak=true; value="..."}]). *)

val strong : string -> t
(** Build a strong ETag from a value. *)

val weak : string -> t
(** Build a weak ETag from a value. *)

val parse : string -> t option
(** Parse a single ETag: [{|"x"|}] or [{|W/"x"|}].
    Returns [None] on invalid input. *)

val parse_list : string -> [`Any | `Tags of t list]
(** Parse an [If-None-Match] or [If-Match] header value.
    - [{|*|}] → [`Any]
    - [{|"a", W/"b"|}] → [`Tags [strong "a"; weak "b"]] *)

val to_string : t -> string
(** Serialize an ETag: [{|"x"|}] or [{|W/"x"|}]. *)

val strong_equal : t -> t -> bool
(** Strong comparison: both tags must be strong and have the same value. *)

val weak_equal : t -> t -> bool
(** Weak comparison: values must match, weakness is ignored. *)

type algo = MD5 | SHA1 | SHA256
(** Hash algorithm for generating ETags from content. *)

val of_string : ?algo:algo -> ?weak:bool -> string -> t
(** Generate an ETag by hashing a string.
    The hash is encoded as lowercase hex. *)

val hasher : ?algo:algo -> unit -> (string -> unit) * (unit -> t)
(** Create an incremental hasher for streaming content.
    Returns a pair [(feed, result)] where:
    - [feed s] feeds a string chunk into the hash;
    - [result ()] finalises and returns the ETag. *)

type verdict = Proceed | Not_modified | Precondition_failed
(** Result of conditional request evaluation. *)

val evaluate :
  meth:Method.t -> req_headers:Headers.t ->
  etag:t option -> last_modified:float option -> exists:bool -> verdict
(** Evaluate conditional headers per RFC 9110 §13.2.2:

    1. [If-Match]: strong comparison. Mismatch → [Precondition_failed] (412).
    2. [If-Unmodified-Since].
    3. [If-None-Match]: weak comparison. Match on GET/HEAD → [Not_modified] (304),
       on other methods → [Precondition_failed] (412). [{|*|}] matches if [exists].
    4. [If-Modified-Since]: only when no [If-None-Match], and only for GET/HEAD.

    Returns [Proceed] when no condition triggers a short-circuit. *)
