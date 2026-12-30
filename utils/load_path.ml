(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*                   Jeremie Dimino, Jane Street Europe                   *)
(*                                                                        *)
(*   Copyright 2018 Jane Street Group LLC                                 *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

open Local_store

module STbl = Misc.Stdlib.String.Tbl

module Dir = struct
  type t = {
    path : string;
    files : string list;
    hidden : bool;
  }

  let path t = t.path
  let files t = t.files
  let hidden t = t.hidden

  let find t fn =
    if List.mem fn t.files then
      Some (Filename.concat t.path fn)
    else
      None

  let find_normalized t fn =
    let fn = Misc.normalized_unit_filename fn in
    let search base =
      if Misc.normalized_unit_filename base = fn then
        Some (Filename.concat t.path base)
      else
        None
    in
    List.find_map search t.files

  (* For backward compatibility reason, simulate the behavior of
     [Misc.find_in_path]: silently ignore directories that don't exist
     + treat [""] as the current directory. *)
  let readdir_compat dir =
    try
      Sys.readdir (if dir = "" then Filename.current_dir_name else dir)
    with Sys_error _ ->
      [||]

  let create ~hidden path =
    { path; files = Array.to_list (readdir_compat path); hidden }
end

(* A registry holds a list of directories, in order of precedence, and
   maps the basenames of their files to full filenames. Files can be looked
   up by their exact name or by their normalized name. Files whose name
   cannot be normalized are left out.

   A name is resolved to the first directory that has a file for it. When
   several files of that directory have the same normalized name, the last
   one, in the order of [Dir.files], is chosen. The mapping thus only
   depends on the list of directories, not on how the list was built.

   The list of directories can only be changed through this interface,
   which keeps the mapping in sync with it.

   The directories are read when they are given to the registry, but the
   mapping is only built by the first lookup that needs it: most compiler
   invocations never look a file up by its exact name, and many never look
   into the hidden directories. *)
module Registry : sig
  type t

  val create : unit -> t

  (* The directories, the first one taking precedence. *)
  val dirs : t -> Dir.t list
  val set_dirs : t -> Dir.t list -> unit

  (* [prepend t dir] adds [dir] in front of the directories: it takes
     precedence over the others. *)
  val prepend : t -> Dir.t -> unit

  (* [append t dir] adds [dir] behind the directories: the others take
     precedence over it. *)
  val append : t -> Dir.t -> unit

  (* Both functions raise [Not_found]. [find_normalized] expects a
     normalized name. *)
  val find : t -> string -> string
  val find_normalized : t -> string -> string
end = struct
  (* A table is [None] until a lookup needs it.

     Invariant: a table that has been built is equal to the one [build]
     would give for [rev_dirs]. *)
  type table = string STbl.t option ref

  type t = {
    rev_dirs : Dir.t list ref; (* in increasing order of precedence *)
    exact : table;
    normalized : table;
  }

  let create () =
    { rev_dirs = s_ref []; exact = s_ref None; normalized = s_ref None }

  let key ~normalized base =
    match Misc.normalized_unit_filename base with
    | Error _ -> None
    | Ok normalized_base -> Some (if normalized then normalized_base else base)

  (* Add [files], which are files of [dir]. With [~shadow:true], they
     replace the files already there, and the last of several files with
     the same name is kept. With [~shadow:false], the files already there
     are kept, and so is the first of several files with the same name. *)
  let add_files ~normalized ~shadow tbl dir files =
    List.iter (fun base ->
        match key ~normalized base with
        | None -> ()
        | Some key ->
            if shadow || not (STbl.mem tbl key) then
              STbl.replace tbl key (Filename.concat dir.Dir.path base))
      files

  let build ~normalized t =
    let size =
      List.fold_left (fun n dir -> n + List.length dir.Dir.files)
        0 !(t.rev_dirs)
    in
    let tbl = STbl.create size in
    (* Since we are starting from an empty table, we can avoid checking
       whether a name is already there simply by adding the directories in
       increasing order of precedence. *)
    List.iter
      (fun dir -> add_files ~normalized ~shadow:true tbl dir dir.Dir.files)
      !(t.rev_dirs);
    tbl

  let force ~normalized t table =
    match !table with
    | Some tbl -> tbl
    | None ->
        let tbl = build ~normalized t in
        table := Some tbl;
        tbl

  (* The tables that are not built yet are left alone: they will be built
     from the updated list of directories. *)
  let update ~shadow t dir files =
    Option.iter (fun tbl -> add_files ~normalized:false ~shadow tbl dir files)
      !(t.exact);
    Option.iter (fun tbl -> add_files ~normalized:true ~shadow tbl dir files)
      !(t.normalized)

  let dirs t = List.rev !(t.rev_dirs)

  let set_dirs t dirs =
    t.rev_dirs := List.rev dirs;
    t.exact := None;
    t.normalized := None

  let prepend t dir =
    update ~shadow:true t dir dir.Dir.files;
    t.rev_dirs := !(t.rev_dirs) @ [dir]

  (* We only add a name if it is not already there, in order to enforce
     left-to-right precedence. The files are added in reverse order so
     that, as in the other cases, the last of several files of [dir] with
     the same name is kept. *)
  let append t dir =
    update ~shadow:false t dir (List.rev dir.Dir.files);
    t.rev_dirs := dir :: !(t.rev_dirs)

  let find t fn = STbl.find (force ~normalized:false t t.exact) fn

  let find_normalized t fn =
    STbl.find (force ~normalized:true t t.normalized) fn
end

let visible_registry = Registry.create ()
let hidden_registry = Registry.create ()

let registry dir =
  if dir.Dir.hidden then hidden_registry else visible_registry

type auto_include_callback =
  (Dir.t -> string -> string option) -> string -> string

let no_auto_include _ _ = raise Not_found
let auto_include_callback = ref no_auto_include

let reset () =
  assert (not Config.merlin || Local_store.is_bound ());
  Registry.set_dirs hidden_registry [];
  Registry.set_dirs visible_registry [];
  auto_include_callback := no_auto_include

let get_visible () = Registry.dirs visible_registry

let get_visible_path_list () =
  List.map Dir.path (Registry.dirs visible_registry)
let get_hidden_path_list () =
  List.map Dir.path (Registry.dirs hidden_registry)

let get_path_list () = get_visible_path_list () @ get_hidden_path_list ()

type paths =
  { visible : string list;
    hidden : string list }

let get_paths () =
  { visible = get_visible_path_list ();
    hidden = get_hidden_path_list () }

let init ~auto_include ~visible ~hidden =
  reset ();
  Registry.set_dirs visible_registry
    (List.map (Dir.create ~hidden:false) visible);
  Registry.set_dirs hidden_registry
    (List.map (Dir.create ~hidden:true) hidden);
  auto_include_callback := auto_include

let remove_dir dir =
  assert (not Config.merlin || Local_store.is_bound ());
  let remove registry =
    let dirs = Registry.dirs registry in
    let remaining = List.filter (fun d -> Dir.path d <> dir) dirs in
    if List.compare_lengths remaining dirs <> 0 then
      Registry.set_dirs registry remaining
  in
  remove visible_registry;
  remove hidden_registry

(* Add the directory at the end of the load path. *)
let add (dir : Dir.t) =
  assert (not Config.merlin || Local_store.is_bound ());
  Registry.append (registry dir) dir

let append_dir = add

let add_dir ~hidden dir = add (Dir.create ~hidden dir)

(* Add the directory at the start of the load path. *)
let prepend_dir (dir : Dir.t) =
  assert (not Config.merlin || Local_store.is_bound ());
  Registry.prepend (registry dir) dir

let is_basename fn = Filename.basename fn = fn

let auto_include_libs libs alert find_in_dir fn =
  let scan (lib, lazy dir) =
    let file = find_in_dir dir fn in
    let alert_and_add_dir _ =
      alert lib;
      append_dir dir
    in
    Option.iter alert_and_add_dir file;
    file
  in
  match List.find_map scan libs with
  | Some base -> base
  | None -> raise Not_found

let auto_include_otherlibs =
  (* Ensure directories are only ever scanned once *)
  let expand = Misc.expand_directory Config.standard_library in
  let otherlibs =
    let read_lib lib = lazy (Dir.create ~hidden:false (expand ("+" ^ lib))) in
    List.map (fun lib -> (lib, read_lib lib)) ["dynlink"; "str"; "unix"] in
  auto_include_libs otherlibs

type visibility = Visible | Hidden

let find_file_in_cache find fn =
  try (find visible_registry fn, Visible) with
  | Not_found -> (find hidden_registry fn, Hidden)

let find fn =
  assert (not Config.merlin || Local_store.is_bound ());
  try
    if is_basename fn && not !Sys.interactive then
      fst (find_file_in_cache Registry.find fn)
    else
      Misc.find_in_path (get_path_list ()) fn
  with Not_found ->
    !auto_include_callback Dir.find fn

let find_normalized_with_visibility fn =
  assert (not Config.merlin || Local_store.is_bound ());
  match Misc.normalized_unit_filename fn with
  | Error _ -> raise Not_found
  | Ok fn_uncap ->
  try
    if is_basename fn && not !Sys.interactive then
      find_file_in_cache Registry.find_normalized fn_uncap
    else
      try
        (Misc.find_in_path_normalized (get_visible_path_list ()) fn, Visible)
      with
      | Not_found ->
        (Misc.find_in_path_normalized (get_hidden_path_list ()) fn, Hidden)
  with Not_found ->
    (!auto_include_callback Dir.find_normalized fn_uncap, Visible)

let find_normalized fn = fst (find_normalized_with_visibility fn)
