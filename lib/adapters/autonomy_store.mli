(** Durable storage for the autonomous cleanup pipeline: policy, engine state, and audit
    log under the XDG config/state directories, guarded by an advisory lock. See the
    implementation for the file layout. *)

open! Core
open Async
module Autonomy = Tmux_recovery_domain.Autonomy

type t

(** Create the store directories and return the store. [?config_home] and [?state_home]
    override the XDG config/state roots (tests use temp dirs). *)
val create : ?config_home:string -> ?state_home:string -> unit -> t Or_error.t

val policy_path : t -> string
val state_path : t -> string
val audit_path : t -> string
val lock_path : t -> string

(** The user's policy. Missing file means the default (off) policy; a corrupt file is an
    error. *)
val load_policy : t -> Autonomy.config Or_error.t

val save_policy : t -> Autonomy.config -> unit Or_error.t

(** The engine state. Missing file means an empty state with the current policy. A corrupt
    or unreadable state file is an error (fail-closed): the engine must not run, and no
    window is ever closed. Historical simulation policies decode to off and their pending
    actions/funnel are discarded in the returned state, even when the policy and engine
    state disagree. Loads do not write files; the runner persists the migrated state
    before saving the policy. *)
val load_state : ?now:Time_ns.t -> t -> Autonomy.state Or_error.t

val save_state : t -> Autonomy.state -> unit Or_error.t

(** Idempotently append audit entries that are not already in the durable log. Safe to
    call repeatedly. This helper never takes the lock: the caller must hold the store's
    advisory lock via the [with_lock] / [with_lock_async] boundary, so lock ownership
    stays at the outer transaction boundary. *)
val sync_audit_unlocked : t -> Autonomy.audit_entry list -> unit Or_error.t

(** The durable audit log, newest first. Corrupt lines are skipped. *)
val read_audit : t -> Autonomy.audit_entry list Or_error.t

(** The synchronous transaction boundary: runs [f] while holding the store's advisory
    lock. The lock blocks until available and is released (and closed) even if [f] raises.
    This and [with_lock_async] are the only lock-taking entry points; every other store
    function is lock-free. *)
val with_lock : t -> f:(unit -> 'a Or_error.t) -> 'a Or_error.t

(** Like [with_lock], but for deferred computations: the lock is held until the returned
    deferred settles (resolves or raises), so asynchronous work (tmux observation,
    snapshots, window close) stays inside the transaction. The blocking acquire runs on
    the main thread, like [with_lock]. *)
val with_lock_async : t -> f:(unit -> 'a Deferred.t) -> 'a Deferred.t
