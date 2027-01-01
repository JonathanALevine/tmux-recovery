open! Core
open Async
module Domain_recovery = Tmux_recovery_domain.Recovery

type t =
  { tmux : Tmux_adapter.config
  ; codex : Codex.config
  }

let create ?socket_name ?codex () =
  { tmux = Tmux_adapter.default_config ?socket_name ()
  ; codex = Option.value codex ~default:(Codex.default_config ())
  }
;;

let workspace t = Tmux_adapter.observe t.tmux
let capture_pane t ~pane_id = Tmux_adapter.capture_pane t.tmux ~pane_id
let close_window t ~window_id = Tmux_adapter.close_window t.tmux ~window_id

let plan t =
  let%bind result = workspace t in
  match result with
  | Error _ as error -> return error
  | Ok workspace ->
    let%map capture = Codex.capture t.codex workspace
    and agy_conversations = Tmux_adapter.capture_agy t.tmux workspace in
    let plan =
      Domain_recovery.plan
        ~codex_resumes:capture.resumes
        ~agy_conversations
        ~codex_detected:capture.detected_panes
        workspace
    in
    Ok
      { plan with
        warnings =
          plan.warnings @ List.map capture.observation_errors ~f:Error.to_string_hum
      }
;;
