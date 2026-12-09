(** {1 Cache-Control header parsing and generation}

    Implements parsing and generation of the Cache-Control header
    per {{:https://tools.ietf.org/html/rfc9111#section-5.2}RFC 9111 §5.2}. *)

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
(** Representation of Cache-Control directives.
    Unknown directives are preserved in [extensions]. *)

val empty : t
(** Empty Cache-Control (no directives). *)

val parse : string -> t
(** Parse a single Cache-Control header value.
    Handles:
    - case-insensitive directive names;
    - quoted numeric values (e.g. [max-age="60"]);
    - duplicate directives (last wins for singular, union for flags);
    - garbage and overflowing numbers (treated as stale per RFC 9111 §4.2.1);
    - [no-cache="Set-Cookie"] and [private="..."] with field lists. *)

val to_string : t -> string
(** Serialize to a stable-order Cache-Control string.
    Order: [max-age], [s-maxage], [no-cache], [no-store],
    [private], [public], [must-revalidate], [proxy-revalidate],
    [no-transform], then [extensions] in insertion order. *)

val of_headers : Headers.t -> t
(** Merge all [Cache-Control] header values and [Pragma: no-cache].
    [Pragma: no-cache] sets [no_cache = true] only if no [Cache-Control]
    header is present (RFC 9111 §3.2.2). *)

val set_in : t -> Headers.t -> Headers.t
(** Set the [Cache-Control] header in a header list,
    removing any existing [Cache-Control] entries. *)

module Expires : sig
  val parse : string -> float option
  (** Parse an [Expires] header value (IMF-fixdate).
      Returns [None] if the date is invalid (RFC 9111 §4.2.1:
      invalid date means "already expired"). *)

  val to_string : float -> string
  (** Format a Unix timestamp as an IMF-fixdate [Expires] value. *)

  val set_in : float -> Headers.t -> Headers.t
  (** Set the [Expires] header from a Unix timestamp. *)
end

val freshness_lifetime : shared:bool -> t -> headers:Headers.t -> float option
(** Compute the freshness lifetime per RFC 9111 §4.2.1:
    - [s-maxage] (shared=true) > [max-age] > [Expires] − [Date]
      > heuristic (10% of ([Date] − [Last-Modified])).
    - Returns [None] when no lifetime can be determined. *)

val is_storable : shared:bool -> t -> bool
(** Decide whether a response with the given Cache-Control is storable.
    - [no-store] → not storable.
    - [private] and shared cache → not storable.
    - Otherwise → storable.
    Note: [no-cache] responses ARE storable (for revalidation). *)
