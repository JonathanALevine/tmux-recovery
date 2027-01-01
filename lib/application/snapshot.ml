open! Core
open Async
module Domain = Tmux_recovery_domain.Native_snapshot
module Recovery = Tmux_recovery_domain.Recovery
module Snapshot = Tmux_recovery_domain.Snapshot
module Workspace = Tmux_recovery_domain.Workspace

type save_preparation =
  | Noop of string
  | Ready of Domain.t * Domain.save_plan

type save_result =
  | Save_noop of string
  | Saved of Snapshot.summary

type restore_result =
  { snapshot_id : Snapshot.Id.t
  ; session_count : int
  ; window_count : int
  ; pane_count : int
  ; application_warnings : string list
  }

type t =
  { native : Native_snapshot.config
  ; resurrect : Resurrect.config
  ; tmux : Tmux_adapter.config
  ; socket_name : string option
  ; tool_version : string
  ; now : unit -> Time_ns.t
  ; nonce : unit -> string
  ; legacy_only : bool
  ; codex : Codex.config
  }

let default_nonce =
  let state = lazy (Random.State.make_self_init ()) in
  fun () -> Random.State.bits (Lazy.force state) land 0x3fffffff |> sprintf "%08x"
;;

let create
  ?directory
  ?native_directory
  ?runtime_directory
  ?socket_name
  ?(tool_version = "dev")
  ?(now = Time_ns.now)
  ?(nonce = default_nonce)
  ?codex
  ()
  =
  let resurrect_default = Resurrect.default_config () in
  let resurrect =
    match directory with
    | None -> resurrect_default
    | Some directory -> { resurrect_default with directory }
  in
  let native_default = Native_snapshot.default_config () in
  let native =
    { native_default with
      directory = Option.value native_directory ~default:native_default.directory
    ; runtime_directory =
        Option.value runtime_directory ~default:native_default.runtime_directory
    }
  in
  { native
  ; resurrect
  ; tmux = Tmux_adapter.default_config ?socket_name ()
  ; socket_name
  ; tool_version
  ; now
  ; nonce
  ; legacy_only = Option.is_some directory && Option.is_none native_directory
  ; codex = Option.value codex ~default:(Codex.default_config ())
  }
;;

let merge_catalogs native legacy =
  let native_snapshots = native.Snapshot.snapshots in
  let legacy_snapshots = legacy.Snapshot.snapshots in
  let legacy_warnings = if legacy.directory_exists then legacy.warnings else [] in
  { Snapshot.directory = native.directory
  ; directory_exists = native.directory_exists || legacy.directory_exists
  ; snapshots = Snapshot.sort_newest_first (native_snapshots @ legacy_snapshots)
  ; warnings = native.warnings @ legacy_warnings
  }
;;

let list t =
  if t.legacy_only
  then Resurrect.list t.resurrect
  else (
    let%map native = Native_snapshot.list t.native
    and legacy = Resurrect.list t.resurrect in
    Or_error.both native legacy
    |> Or_error.map ~f:(fun (native, legacy) -> merge_catalogs native legacy))
;;

let show t id =
  match Snapshot.Id.kind id with
  | Resurrect -> Resurrect.show t.resurrect id
  | Native ->
    let%map catalog = Native_snapshot.list t.native in
    Or_error.bind catalog ~f:(fun catalog ->
      match Snapshot.find catalog id with
      | Some summary -> Ok summary
      | None ->
        Or_error.error_s
          [%message "native snapshot not found" (Snapshot.Id.to_string id : string)])
;;

let without_bootstrap workspace =
  let sessions =
    Map.data workspace.Workspace.sessions
    |> List.filter ~f:(fun session -> not (String.equal session.name "restore-bootstrap"))
  in
  let session_ids =
    List.map sessions ~f:(fun session -> session.Workspace.Session.id)
    |> String.Set.of_list
  in
  let links =
    List.filter workspace.window_links ~f:(fun link ->
      Set.mem session_ids link.session_id)
  in
  let window_ids =
    List.map links ~f:(fun link -> link.Workspace.Window_link.window_id)
    |> String.Set.of_list
  in
  let windows =
    Map.data workspace.windows
    |> List.filter ~f:(fun window -> Set.mem window_ids window.Workspace.Window.id)
  and panes =
    Map.data workspace.panes
    |> List.filter ~f:(fun pane -> Set.mem window_ids pane.Workspace.Pane.window_id)
  in
  Workspace.create ~source:Live ~server:workspace.server sessions windows links panes
  |> Result.map_error ~f:(fun errors -> Error.of_string (String.concat errors ~sep:"; "))
;;

let prepare_save t ~trigger =
  let%bind observed = Tmux_adapter.observe ~for_snapshot:true t.tmux in
  match observed with
  | Error _ as error -> return error
  | Ok workspace when not workspace.server.available ->
    return (Ok (Noop "no tmux server is running"))
  | Ok observed ->
    (match without_bootstrap observed with
     | Error _ as error -> return error
     | Ok workspace when Map.is_empty workspace.sessions || Map.is_empty workspace.panes
       -> return (Ok (Noop "tmux contains no real sessions to save"))
     | Ok workspace ->
       let created_at = t.now () in
       (match Snapshot.Id.create_native ~created_at ~nonce:(t.nonce ()) with
        | Error _ as error -> return error
        | Ok id ->
          let%map capture = Codex.capture t.codex workspace
          and agy_conversations = Tmux_adapter.capture_agy t.tmux workspace in
          let codex_unresolved =
            Set.diff
              capture.detected_panes
              (Map.keys capture.resumes |> String.Set.of_list)
          in
          if not (List.is_empty capture.observation_errors)
          then Error (Error.of_list capture.observation_errors)
          else
            Domain.create
              ~codex_resumes:capture.resumes
              ~agy_conversations
              ~codex_unresolved
              ~id
              ~created_at
              ~trigger
              ~tool_version:t.tool_version
              workspace
            |> Or_error.map ~f:(fun snapshot ->
              Ready (snapshot, Domain.save_plan ~directory:t.native.directory snapshot))))
;;

let save t ~trigger =
  let%bind prepared = prepare_save t ~trigger in
  match prepared with
  | Error _ as error -> return error
  | Ok (Noop reason) -> return (Ok (Save_noop reason))
  | Ok (Ready (snapshot, _)) ->
    let%bind saved = Native_snapshot.save t.native ~socket_name:t.socket_name snapshot in
    (match saved with
     | Error _ as error -> return error
     | Ok summary ->
       let%map pruned = Native_snapshot.prune t.native ~now:(t.now ()) in
       let summary =
         match pruned with
         | Ok _ -> summary
         | Error error ->
           { summary with
             warnings =
               [%string
                 "snapshot committed, but retention failed: %{Error.to_string_hum error \
                  |> String.strip}"]
               :: summary.warnings
           }
       in
       Ok (Saved summary))
;;

let load_native t id = Native_snapshot.load t.native id
let resolve_native t selector = Native_snapshot.resolve t.native selector
let prune t = Native_snapshot.prune t.native ~now:(t.now ())

let prepare_import_resurrect t legacy_id =
  let%map workspace = Resurrect.load_workspace t.resurrect legacy_id in
  let open Or_error.Let_syntax in
  let%bind workspace in
  let created_at = t.now () in
  let%bind id = Snapshot.Id.create_native ~created_at ~nonce:(t.nonce ()) in
  let%map snapshot =
    Domain.create ~id ~created_at ~trigger:Import ~tool_version:t.tool_version workspace
  in
  snapshot, Domain.save_plan ~directory:t.native.directory snapshot
;;

let import_resurrect t legacy_id =
  let open Deferred.Or_error.Let_syntax in
  let%bind snapshot, _plan = prepare_import_resurrect t legacy_id in
  Native_snapshot.save t.native ~socket_name:t.socket_name snapshot
;;

let prepare_restore t id =
  let%map snapshot = load_native t id in
  Or_error.map snapshot ~f:(Domain.restore_plan ?socket_name:t.socket_name)
;;

(* Resolve Codex identities before starting applications. A blocked pane can also be a
   shell with an unresolved Codex child in the original snapshot. *)
let prepare_applications t snapshot ~launch_applications =
  let plan = (Domain.restore_plan snapshot).recovery in
  Deferred.List.fold
    plan.decisions
    ~init:(String.Map.empty, [])
    ~f:(fun (resumes, close) decision ->
      let pane = decision.Recovery.pane_id in
      match decision.action with
      | Blocked -> return (resumes, (pane, decision.reason) :: close)
      | Resume when launch_applications ->
        let resume = Map.find_exn snapshot.codex_resumes pane in
        let%map validated = Codex.validate t.codex resume in
        (match validated with
         | Ok None -> resumes, (pane, "saved thread no longer available") :: close
         | Ok (Some launch) -> Map.set resumes ~key:pane ~data:(Ok launch), close
         | Error error -> Map.set resumes ~key:pane ~data:(Error error), close)
      | Resume | Shell_fallback | Restart | Restart_clean -> return (resumes, close))
  >>| fun (resumes, close) -> plan.decisions, resumes, List.rev close
;;

let restart_applications t (snapshot : Domain.t) restored decisions resumes =
  Deferred.List.fold decisions ~init:[] ~f:(fun warnings decision ->
    let saved_id = decision.Recovery.pane_id in
    let pane_id = Map.find_exn restored.Tmux_adapter.pane_ids saved_id in
    let warn_on_error result =
      match result with
      | Ok () -> warnings
      | Error error ->
        [%string "%{saved_id}: %{Error.to_string_hum error |> String.strip}"] :: warnings
    in
    match decision.action, decision.executable with
    | Resume, _ ->
      (match Map.find resumes saved_id with
       | None -> return warnings
       | Some (Error error) -> return (warn_on_error (Error error))
       | Some (Ok (launch : Codex.launch)) ->
         Tmux_adapter.resume_codex
           t.tmux
           ~pane_id
           ~cwd:launch.cwd
           ~executable:launch.executable
           ~thread_id:launch.thread_id
           ~bypass_approvals:launch.bypass_approvals
         >>| warn_on_error)
    | (Restart | Restart_clean), Some executable ->
      let pane = Map.find_exn snapshot.workspace.panes saved_id in
      (match Map.find snapshot.agy_conversations saved_id with
       | Some conversation_id ->
         Tmux_adapter.resume_agy t.tmux ~pane_id ~cwd:pane.cwd ~conversation_id
       | None -> Tmux_adapter.restart_approved t.tmux ~pane_id ~cwd:pane.cwd ~executable)
      >>| warn_on_error
    | (Blocked | Shell_fallback), _ | _, None -> return warnings)
;;

let restore_unlocked t id ~launch_applications =
  let open Deferred.Or_error.Let_syntax in
  let%bind snapshot = load_native t id in
  let%bind decisions, resumes, close =
    prepare_applications t snapshot ~launch_applications |> Deferred.ok
  in
  let%bind restored = Tmux_adapter.restore_workspace t.tmux snapshot.workspace in
  let%bind observed = Tmux_adapter.observe t.tmux in
  let%bind () =
    match Tmux_adapter.verify_restored ~saved:snapshot.workspace ~observed restored with
    | Ok () -> return ()
    | Error error ->
      Deferred.bind (Tmux_adapter.destroy_restored t.tmux restored) ~f:(fun () ->
        Deferred.return (Error error))
  in
  (* Restore the original split layout first. tmux then reflows surviving panes and
     removes empty windows and sessions, including linked windows. Only target the fresh
     pane IDs returned by this restore. *)
  let%bind () =
    Deferred.Or_error.List.iter close ~how:`Sequential ~f:(fun (saved_id, _) ->
      Tmux_adapter.close_restored_pane t.tmux restored ~saved_id)
  in
  let%bind final =
    if List.is_empty close then return observed else Tmux_adapter.observe t.tmux
  in
  let%bind application_warnings =
    if launch_applications
    then restart_applications t snapshot restored decisions resumes |> Deferred.ok
    else return []
  in
  let closed =
    List.map close ~f:(fun (pane, reason) ->
      [%string "closed unresolved Codex pane %{pane}: %{reason}"])
  in
  return
    { snapshot_id = id
    ; session_count = Map.length final.sessions
    ; window_count = Map.length final.windows
    ; pane_count = Map.length final.panes
    ; application_warnings = closed @ List.rev application_warnings
    }
;;

let restore t selector ~launch_applications =
  Native_snapshot.with_operation_lock t.native ~socket_name:t.socket_name (fun () ->
    let open Deferred.Or_error.Let_syntax in
    let%bind id = resolve_native t selector in
    restore_unlocked t id ~launch_applications)
;;
