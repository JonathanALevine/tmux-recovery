open! Core
open Async
module Recovery = Tmux_recovery_domain.Recovery
module Workspace = Tmux_recovery_domain.Workspace

type config =
  { codex_home : string
  ; state_database : string
  ; logs_database : string
  ; executable_candidates : string list
  ; process_executable : string
  }

type launch =
  { executable : string
  ; cwd : string
  ; thread_id : string
  ; bypass_approvals : bool
  }

type capture =
  { resumes : Recovery.Codex_resume.t String.Map.t
  ; detected_panes : String.Set.t
  ; observation_errors : Error.t list
  }

let create ~codex_home ~executable_candidates ~process_executable =
  { codex_home
  ; state_database = Filename.concat codex_home "state_5.sqlite"
  ; logs_database = Filename.concat codex_home "logs_2.sqlite"
  ; executable_candidates
  ; process_executable
  }
;;

let default_config () =
  let home = Sys.getenv "HOME" |> Option.value ~default:"." in
  let codex_home =
    Sys.getenv "CODEX_HOME" |> Option.value ~default:(Filename.concat home ".codex")
  in
  let path_candidates =
    Sys.getenv "PATH"
    |> Option.value ~default:""
    |> String.split ~on:':'
    |> List.filter ~f:(Fn.non String.is_empty)
    |> List.map ~f:(fun directory -> Filename.concat directory "codex")
  in
  let configured_candidate = Sys.getenv "TMUX_RECOVERY_CODEX" |> Option.to_list in
  create
    ~codex_home
    ~process_executable:"ps"
    ~executable_candidates:
      (configured_candidate
       @ [ Filename.concat home ".local/bin/codex"
         ; Filename.concat home "bin/codex"
         ; "/opt/homebrew/bin/codex"
         ; "/usr/local/bin/codex"
         ; "/usr/bin/codex"
         ]
       @ path_candidates)
;;

let transient_database_error error =
  let message = Error.to_string_hum error in
  List.exists [ "CANTOPEN"; "BUSY"; "LOCKED"; "IOERR" ] ~f:(fun code ->
    String.is_substring message ~substring:code)
;;

let with_readonly_database path f =
  match Sys_unix.file_exists path with
  | `No -> Or_error.error_s [%message "Codex database is unavailable" path]
  | `Unknown -> Or_error.error_s [%message "could not inspect Codex database" path]
  | `Yes ->
    let read () =
      Or_error.try_with (fun () ->
        (* An idle WAL database may have no -wal/-shm files. Apple's SQLite can open it
           READONLY but then fail its first SELECT with CANTOPEN. Allow SQLite to manage
           those sidecars without creating a missing database, and prohibit SQL writes
           before issuing any provider query. *)
        let database = Sqlite3.db_open ~mode:`NO_CREATE path in
        Exn.protect
          ~f:(fun () ->
            Sqlite3.busy_timeout database 1000;
            Sqlite3.exec database "PRAGMA query_only=ON" |> Sqlite3.Rc.check;
            f database)
          ~finally:(fun () -> ignore (Sqlite3.db_close database : bool)))
      |> Or_error.join
    in
    let rec retry = function
      | [] -> read ()
      | delay :: remaining ->
        (match read () with
         | Error error when transient_database_error error ->
           ignore (Core_unix.nanosleep delay : float);
           retry remaining
         | result -> result)
    in
    retry [ 0.02; 0.05; 0.1; 0.25 ]
    |> Result.map_error ~f:(fun error ->
      Error.tag error ~tag:("Codex database read failed: " ^ path))
;;

let sql_text value = "'" ^ String.substr_replace_all value ~pattern:"'" ~with_:"''" ^ "'"

let query_one database sql row =
  Or_error.try_with (fun () ->
    let result = ref None in
    let code =
      Sqlite3.exec_not_null_no_headers
        database
        ~cb:(fun columns -> if Option.is_none !result then result := Some (row columns))
        sql
    in
    if not (Sqlite3.Rc.is_success code)
    then
      raise_s
        [%message
          "Codex SQLite query failed"
            ~code:(Sqlite3.Rc.to_string code)
            ~extended_code:(Sqlite3.extended_errcode_int database : int)
            ~detail:(Sqlite3.errmsg database)];
    !result)
;;

let unrestricted_policy policy =
  Or_error.try_with (fun () ->
    let open Yojson.Safe.Util in
    let kind = Yojson.Safe.from_string policy |> member "type" |> to_string in
    String.equal kind "disabled" || String.equal kind "danger-full-access")
  |> Result.ok
  |> Option.value ~default:false
;;

let resume_of_row columns =
  let thread_id = columns.(0)
  and cwd = columns.(1)
  and approval_mode = columns.(2)
  and sandbox_policy = columns.(3) in
  Recovery.Codex_resume.create
    ~thread_id
    ~cwd
    ~bypass_approvals:
      (String.equal approval_mode "never" && unrestricted_policy sandbox_policy)
  |> Or_error.ok_exn
;;

let state_by_thread database thread_id =
  query_one
    database
    [%string
      "SELECT id, cwd, approval_mode, sandbox_policy FROM threads WHERE id = %{sql_text \
       thread_id} AND archived = 0 AND source IN ('cli', 'vscode') LIMIT 1"]
    resume_of_row
;;

let latest_state_by_cwd database cwd =
  let current =
    "SELECT id, cwd, approval_mode, sandbox_policy FROM threads WHERE cwd = ? AND \
     archived = 0 AND source IN ('cli', 'vscode') ORDER BY updated_at_ms DESC, \
     updated_at DESC, id DESC LIMIT 1"
  and legacy =
    "SELECT id, cwd, approval_mode, sandbox_policy FROM threads WHERE cwd = ? AND \
     archived = 0 AND source IN ('cli', 'vscode') ORDER BY updated_at DESC, id DESC \
     LIMIT 1"
  in
  let query sql =
    query_one
      database
      (String.substr_replace_all sql ~pattern:"?" ~with_:(sql_text cwd))
      resume_of_row
  in
  match query current with
  | Ok _ as result -> result
  | Error _ -> query legacy
;;

let lookup_latest_for_cwd config ~cwd =
  with_readonly_database config.state_database (fun database ->
    latest_state_by_cwd database cwd)
;;

let thread_for_pid database pid =
  query_one
    database
    [%string
      "SELECT thread_id FROM logs WHERE process_uuid LIKE 'pid:%{pid#Int}:%' AND \
       thread_id IS NOT NULL ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1"]
    (fun columns -> columns.(0))
;;

let thread_for_processes config pids =
  match pids with
  | [] -> Ok None
  | _ ->
    with_readonly_database config.logs_database (fun database ->
      let rec find = function
        | [] -> Ok None
        | pid :: rest ->
          (match thread_for_pid database pid with
           | Ok None -> find rest
           | (Ok (Some _) | Error _) as result -> result)
      in
      find pids)
;;

let lookup_for_processes
  ?explicit_thread_id
  ?(allow_cwd_fallback = true)
  config
  ~pids
  ~fallback_cwd
  =
  let state_by_thread_id thread_id =
    with_readonly_database config.state_database (fun database ->
      state_by_thread database thread_id)
  in
  match explicit_thread_id with
  | Some thread_id -> state_by_thread_id thread_id
  | None ->
    let from_process =
      match thread_for_processes config pids with
      | Error _ as error -> error
      | Ok None -> Ok None
      | Ok (Some thread_id) -> state_by_thread_id thread_id
    in
    (match from_process with
     | Ok (Some _) as result -> result
     | (Error _ | Ok None) when allow_cwd_fallback ->
       lookup_latest_for_cwd config ~cwd:fallback_cwd
     | Error _ as error -> error
     | Ok None -> Ok None)
;;

let subagent_source source =
  match Or_error.try_with (fun () -> Yojson.Safe.from_string source) with
  | Ok (`Assoc [ ("subagent", `Assoc _) ]) -> true
  | _ -> false
;;

let lookup_for_writer_locks config thread_ids ~shared_client =
  with_readonly_database config.state_database (fun database ->
    let open Or_error.Let_syntax in
    let%bind candidates =
      if Set.length thread_ids = 1
      then Ok (Set.to_list thread_ids)
      else
        Set.to_list thread_ids
        |> List.map ~f:(fun thread_id ->
          let%map source =
            query_one
              database
              [%string
                "SELECT source FROM threads WHERE id = %{sql_text thread_id} LIMIT 1"]
              (fun columns -> columns.(0))
          in
          (* Only confirmed subagent records can be excluded. Missing or unknown records
             must still count against an unambiguous identity. *)
          if Option.exists source ~f:subagent_source then None else Some thread_id)
        |> Or_error.combine_errors
        |> Or_error.map ~f:List.filter_opt
    in
    match candidates with
    | [] -> Ok None
    | [ thread_id ] -> state_by_thread database thread_id
    | _ ->
      (* Multiple locks are a successful observation, even when they cannot identify this
         pane. Do not let one ambiguous pane stop the save. *)
      (match shared_client candidates with
       | None -> Ok None
       | Some id -> state_by_thread database id))
;;

type process =
  { pid : int
  ; parent : int
  ; command : string
  }

let parse_process line =
  let take_word value =
    let value = String.lstrip value in
    match String.lsplit2 value ~on:' ' with
    | None -> value, ""
    | Some (word, remainder) -> word, remainder
  in
  let pid, remainder = take_word line in
  let parent, command = take_word remainder in
  match Int.of_string_opt pid, Int.of_string_opt parent with
  | Some pid, Some parent -> Some { pid; parent; command = String.strip command }
  | _ -> None
;;

let command_is_codex command =
  let command = String.lowercase command in
  let words = String.split command ~on:' ' |> List.filter ~f:(Fn.non String.is_empty) in
  List.exists words ~f:(fun word ->
    let basename = Filename.basename word in
    String.equal basename "codex"
    || String.equal basename "codex.exe"
    || String.is_substring word ~substring:"/codex/bin/codex"
    || String.is_substring word ~substring:"/@openai/codex/")
;;

let explicit_resume_thread_id command =
  let words = String.split command ~on:' ' |> List.filter ~f:(Fn.non String.is_empty) in
  if not (List.mem words "resume" ~equal:String.equal)
  then None
  else
    List.find words ~f:(fun word ->
      Recovery.Codex_resume.create ~thread_id:word ~cwd:"/" ~bypass_approvals:false
      |> Result.is_ok)
;;

let pane_processes processes =
  let children =
    List.fold processes ~init:Int.Map.empty ~f:(fun children process ->
      Map.add_multi children ~key:process.parent ~data:process)
  in
  let rec walk depth pid visited =
    if Set.mem visited pid
    then [], visited
    else (
      let visited = Set.add visited pid in
      Map.find_multi children pid
      |> List.fold ~init:([], visited) ~f:(fun (found, visited) child ->
        let descendants, visited = walk (depth + 1) child.pid visited in
        ((depth + 1, child) :: descendants) @ found, visited))
  in
  let by_pid =
    List.fold processes ~init:Int.Map.empty ~f:(fun map process ->
      Map.set map ~key:process.pid ~data:process)
  in
  fun (pane : Workspace.Pane.t) ->
    Option.value_map pane.pid ~default:[] ~f:(fun pid ->
      let root = Map.find by_pid pid |> Option.to_list |> List.map ~f:(fun p -> 0, p) in
      root @ fst (walk 0 pid Int.Set.empty))
;;

(* Writer locks identify the conversations actually open now, including after /resume.
   Codex may hold both interactive and subagent locks in the same process; durable source
   metadata distinguishes them without relying on logs or stale argv. *)
let thread_lock_sets_by_pid ~codex_home lines =
  let directory = Filename.concat codex_home "thread-writer-locks" in
  let _, locks =
    List.fold lines ~init:(None, Int.Map.empty) ~f:(fun (pid, locks) line ->
      if String.is_prefix line ~prefix:"p"
      then Int.of_string_opt (String.drop_prefix line 1), locks
      else if String.is_prefix line ~prefix:"n"
      then (
        let path = String.drop_prefix line 1 in
        match pid, String.chop_suffix (Filename.basename path) ~suffix:".lock" with
        | Some pid, Some thread_id when String.equal (Filename.dirname path) directory ->
          (match
             Recovery.Codex_resume.create ~thread_id ~cwd:"/" ~bypass_approvals:false
           with
           | Error _ -> pid |> Option.some, locks
           | Ok _ ->
             ( Some pid
             , Map.update locks pid ~f:(fun existing ->
                 Set.add (Option.value existing ~default:String.Set.empty) thread_id) ))
        | _ -> pid, locks)
      else pid, locks)
  in
  locks
;;

let thread_locks_by_pid ~codex_home lines =
  thread_lock_sets_by_pid ~codex_home lines
  |> Map.filter_map ~f:(fun ids -> if Set.length ids = 1 then Set.min_elt ids else None)
;;

let parse_processes lines =
  Or_error.bind lines ~f:(fun lines ->
    List.filter lines ~f:(fun line -> not (String.is_empty (String.strip line)))
    |> List.map ~f:(fun line ->
      Or_error.of_option
        (parse_process line)
        ~error:(Error.of_string "could not parse the process inventory"))
    |> Or_error.combine_errors)
;;

let capture_from_observations config workspace ~processes ~open_files =
  let processes = parse_processes processes in
  let errors = ref [] in
  let record_error label = function
    | Ok _ -> ()
    | Error error -> errors := Error.tag error ~tag:label :: !errors
  in
  record_error "process scan failed" processes;
  record_error "Codex writer-lock scan failed" open_files;
  let process_scan_failed = Result.is_error processes in
  let processes = Result.ok processes |> Option.value ~default:[] in
  let locks =
    thread_lock_sets_by_pid
      ~codex_home:config.codex_home
      (Result.ok open_files |> Option.value ~default:[])
  in
  let related = pane_processes processes in
  let detected_panes =
    Map.data workspace.Workspace.panes
    |> List.filter_map ~f:(fun pane ->
      let related_processes = related pane in
      let detected =
        String.equal
          (pane.current_command |> Filename.basename |> String.lowercase)
          "codex"
        || (process_scan_failed
            && Map.find workspace.windows pane.window_id
               |> Option.exists ~f:(fun window ->
                 String.equal (String.lowercase window.Workspace.Window.name) "codex"))
        || List.exists related_processes ~f:(fun (_, process) ->
          command_is_codex process.command)
      in
      if not detected then None else Some (pane, related_processes))
  in
  let clients =
    List.map detected_panes ~f:(fun (pane, related) ->
      let clients =
        List.filter related ~f:(fun (_, process) -> command_is_codex process.command)
        |> List.sort ~compare:(fun (left, _) (right, _) -> Int.ascending left right)
        |> List.map ~f:snd
      in
      pane, clients)
  in
  (* A listening app-server may hold the locks for multiple tmux clients. Only match an
     explicit client when every candidate is accounted for by exactly one distinct
     top-level client. Never use stale argv to break a tie between multiple locks held by
     the interactive process itself. *)
  let client_id clients =
    Option.bind (List.hd clients) ~f:(fun client ->
      explicit_resume_thread_id client.command)
  in
  let client_ids = List.filter_map clients ~f:(fun (_, group) -> client_id group) in
  let shared_client group owner candidates =
    let words = String.split owner.command ~on:' ' in
    match List.hd group, client_id group with
    | Some client, Some id
      when client.pid <> owner.pid
           && List.mem words "app-server" ~equal:String.equal
           && List.mem words "--listen" ~equal:String.equal
           && List.mem candidates id ~equal:String.equal
           && List.for_all candidates ~f:(fun candidate ->
             List.count client_ids ~f:(String.equal candidate) = 1) -> Some id
    | _ -> None
  in
  let resumes =
    clients
    |> List.filter_map ~f:(fun (pane, group) ->
      let held_locks =
        List.find_map group ~f:(fun process ->
          Option.map (Map.find locks process.pid) ~f:(fun ids -> process, ids))
      in
      let resume =
        match held_locks with
        | Some (owner, ids) ->
          lookup_for_writer_locks config ids ~shared_client:(shared_client group owner)
        | None ->
          let pids = List.map group ~f:(fun process -> process.pid) in
          let explicit_thread_id =
            List.find_map group ~f:(fun process ->
              explicit_resume_thread_id process.command)
          in
          lookup_for_processes
            ?explicit_thread_id
            ~allow_cwd_fallback:false
            config
            ~pids
            ~fallback_cwd:pane.cwd
      in
      record_error ("Codex identity lookup failed for " ^ pane.id) resume;
      resume
      |> Result.ok
      |> Option.join
      |> Option.map ~f:(fun resume ->
        pane.id, { resume with Recovery.Codex_resume.cwd = pane.cwd }))
    |> String.Map.of_alist_reduce ~f:(fun _ right -> right)
  in
  { resumes
  ; detected_panes =
      List.map detected_panes ~f:(fun (pane, _) -> pane.Workspace.Pane.id)
      |> String.Set.of_list
  ; observation_errors = List.rev !errors
  }
;;

let rec capture_once config workspace ~retry =
  let%bind processes =
    Process.run_lines
      ~prog:config.process_executable
      ~args:[ "-ww"; "-axo"; "pid=,ppid=,command=" ]
      ()
  in
  (* Unrelated processes can exit between ps and lsof, invalidating an otherwise healthy
     snapshot. Restrict the scan to the observed panes. *)
  let related =
    pane_processes (parse_processes processes |> Result.ok |> Option.value ~default:[])
  in
  let codex_pids =
    Map.data workspace.Workspace.panes
    |> List.concat_map ~f:related
    |> List.filter_map ~f:(fun (_, process) ->
      Option.some_if (command_is_codex process.command) process.pid)
    |> List.dedup_and_sort ~compare:Int.compare
    |> List.map ~f:Int.to_string
  in
  let%bind open_files =
    if List.is_empty codex_pids
    then return (Ok [])
    else
      Process.run_lines
        ~prog:
          (match Sys_unix.file_exists "/usr/sbin/lsof" with
           | `Yes -> "/usr/sbin/lsof"
           | `No | `Unknown -> "lsof")
        ~args:[ "-n"; "-P"; "-w"; "-p"; String.concat codex_pids ~sep:","; "-Fpn" ]
        ()
  in
  match open_files with
  | Error _ when retry -> capture_once config workspace ~retry:false
  | _ ->
    (* Failed lsof output can contain a partial list of private file names. *)
    let open_files =
      Result.map_error open_files ~f:(fun _ ->
        Error.of_string "lsof could not inspect the Codex processes after retry")
    in
    In_thread.run (fun () ->
      capture_from_observations config workspace ~processes ~open_files)
;;

let capture config workspace = capture_once config workspace ~retry:true

let executable config =
  List.find config.executable_candidates ~f:(fun path ->
    match Sys_unix.file_exists path with
    | `No | `Unknown -> false
    | `Yes -> Result.is_ok (Core_unix.access path [ `Exec ]))
  |> Or_error.of_option ~error:(Error.of_string "Codex is not installed or executable")
;;

let validate config resume =
  In_thread.run (fun () ->
    let open Or_error.Let_syntax in
    let%bind current =
      with_readonly_database config.state_database (fun database ->
        state_by_thread database resume.Recovery.Codex_resume.thread_id)
    in
    match current with
    | None -> Ok None
    | Some current ->
      let%bind executable = executable config in
      let cwd =
        match Sys_unix.is_directory resume.cwd with
        | `Yes -> resume.cwd
        | `No | `Unknown -> current.cwd
      in
      let%map () =
        match Sys_unix.is_directory cwd with
        | `Yes -> Ok ()
        | `No | `Unknown ->
          Or_error.error_s [%message "Codex working directory is unavailable" cwd]
      in
      Some
        { executable
        ; cwd
        ; thread_id = resume.thread_id
        ; bypass_approvals = resume.bypass_approvals
        })
;;
