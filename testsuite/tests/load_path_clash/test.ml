(* TEST
 include ocamlcommon;
*)

(* When a directory contains two files with the same normalized name
   (such as [Foo.cmi] and [foo.cmi]), the file that is found must not
   depend on how the directory entered the load path. *)

let dir = Filename.temp_dir "load_path_clash" ""

let other = Filename.temp_dir "load_path_clash_other" ""

let touch dir name = close_out (open_out (Filename.concat dir name))

(* On a case-insensitive file system, the second file is the first one:
   the test is then trivially satisfied. *)
let () =
  touch dir "Foo.cmi";
  touch dir "foo.cmi";
  touch other "bar.cmi"

let init visible =
  Load_path.init ~auto_include:Load_path.no_auto_include ~visible ~hidden:[]

let find () = Load_path.find_normalized "foo.cmi"

let lookup () = ignore (Load_path.find_normalized "bar.cmi")

let reference =
  init [dir];
  find ()

let check name setup =
  setup ();
  Printf.printf "%s: %s\n" name
    (if String.equal (find ()) reference then "same file" else "DIFFERENT FILE")

let () =
  check "initial, after a lookup" (fun () ->
    init [other; dir];
    lookup ());
  check "appended" (fun () ->
    init [other];
    Load_path.add_dir ~hidden:false dir);
  check "appended after a lookup" (fun () ->
    init [other];
    lookup ();
    Load_path.add_dir ~hidden:false dir);
  check "prepended" (fun () ->
    init [other];
    Load_path.prepend_dir (Load_path.Dir.create ~hidden:false dir));
  check "prepended after a lookup" (fun () ->
    init [other];
    lookup ();
    Load_path.prepend_dir (Load_path.Dir.create ~hidden:false dir));
  check "after the removal of another directory" (fun () ->
    init [other];
    Load_path.add_dir ~hidden:false dir;
    lookup ();
    Load_path.remove_dir other)

let () =
  List.iter (fun (dir, files) ->
      List.iter (fun f ->
          try Sys.remove (Filename.concat dir f) with Sys_error _ -> ())
        files;
      Sys.rmdir dir)
    [dir, ["Foo.cmi"; "foo.cmi"]; other, ["bar.cmi"]]
