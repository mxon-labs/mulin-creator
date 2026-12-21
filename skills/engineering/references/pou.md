# POUs

**A POU is a container; LD, C++, and ST are languages used inside one.** Most mistakes
here come from treating "a ladder POU" and "a C++ POU" as two different kinds of object.
They are not — they are the same kind of object, and only what lives inside differs.

- There are **three POU types — `prg`, `fc`, `fb`** (`pouType` in `list_pous`·`add_pou`) — and that is what the path segment
  after `/pou/` names. Get the names from `list_pous`; don't invent them.
- **The page path `/pou/prg|fc|fb/<name>` doesn't distinguish LD from C++ POUs.** They open
  exactly the same way, so the path is not what tells you the language. Each `list_pous`
  entry carries a `language` field — `"ld"` or `"cxx"` — and the listing can be filtered by
  it, so **don't open a POU just to find out what it is.**
- **`list_pous` names are not page paths.** With `builtin: true` the listing also carries
  system FC/FBs, and those have no page at all — assembling `/pou/fc/ADD` and opening it
  gets `page.not_found`. **Page paths come from `list_pages`, and only from there.**
- **Some tools only work while the POU's editor is open** — that is why `open_page` comes
  before touching ladder or adding variables, not after a call fails.

## FB methods live under their FB

A function block can own **methods** — named operations with their own variable table and
body (LD or C++) that read and write the FB's members. They are not POUs of their own:
`list_pous` shows them in a `methods` array on the FB entry, never as top-level entries.

- **Two spellings, one for each kind of tool.** Page tools take the path
  `/pou/fb/<FB>/<method>` (from `list_pages`, as always). Tools that take a POU name —
  `get_ld_networks`·`set_ld_networks`·`*_ld_element`·`get_cxx_text`·`set_cxx_text`·the
  variable tools — take `"<FB>.<method>"`. Task, rename and delete tools don't accept methods.
- **In ladder a method call is a box** with `function: "<FB type>.<method>"` and the FB
  instance in `instance` — the same shape as an FB box. `get_ld_networks` reports method boxes
  that way, so a read can be written back as is.
- **`add_method` creates one** (`fb`, `name`, optional `language`·`access`·`returnType`). Method
  names only need to be unique inside their FB, but an instruction name (`SCALE`, `ADD` …) is
  still a reserved word and is refused. Give `returnType` (`BOOL`, `DINT`, a user DUT …) to get a
  return value; leave it out for none. No tool changes it afterwards — the user does that from
  the method's **Property** in the project tree.
- **A `private` method can only be called from its own FB's body and methods.** Calling it
  from anywhere else builds with error `EMD02231`.

## Structure tools answer their own dialogs

`add_pou`·`delete_pou`·`rename_pou` change the structure; what is *inside* a POU is changed
by the language's own tools (`*_ld_*` for ladder) or by the editor. The two destructive
ones don't behave the way a GUI user would expect.

- **`delete_pou` presses Yes on the confirmation dialog itself.** The user never sees
  "really delete?", so **you** are the only checkpoint. Ask before calling it unless the
  user asked for that deletion on the spot.
- **Deleting a C++ POU deletes its C++ folder too** (`Cxx/<Prg|Fb|Fc>/<project tree folder>/<short name>/`)
  — source the user wrote by hand, gone, with **nothing in this tool set that can undo it.**
- Deletion is refused with `pou.delete_unsafe` when the project tree's selection doesn't
  match the target. That is a safety check firing, not a bug to work around: the underlying
  UI path deletes *everything selected*, so the tool refuses rather than risk taking more
  than you named. Built-in FC/FBs are refused separately with `pou.builtin_readonly`.
- **`rename_pou` closes its own warning dialog** and returns the text as
  `pou.rename_failed`. So a rename failure arrives as an ordinary error response — there is
  no dialog left open for you to find, and nothing for the user to click.

## Namespaces

- **Put an FC or FB in a namespace when you create it** — `add_pou` with `namespace:
  "Conveyor"`, or `name: "Conveyor.Belt"`. Giving both is fine only if they agree;
  otherwise it is `namespace.mismatch`. A PRG never has one.
- **The short name of a namespaced element can't also be a global name**, and a namespace's
  first segment can't be a global name either — `pou.invalid_name` says which one collides.
  `Mulin`·`Redundancy`·`Controller`·`Project` can't start a namespace.
- **Moving is `rename_pou`.** A dotted `newName` moves it there; a bare `newName` keeps the
  namespace it has; `namespace: ""` moves it back to the global scope. Instance variables
  and ladder boxes follow by themselves, and so does C++: the `namespace` block wrapping a
  C++ POU's own code, qualified names (`::Conveyor::Belt`) in other C++ files, and — when
  the short name changes — `#include` paths. A C++ POU's folder is its project-tree folder
  plus its short name, so a namespace-only move leaves the folder where it is.
- **To put everything in a tree folder into a namespace, use `apply_folder_namespace`**, not one
  `update_pou`/`update_dut` per item. It is one plan: all-or-nothing, and one Ctrl+Z undoes it.
  Per-item calls leave one undo step each and can stop halfway. Sub-folders with their own
  namespace value are skipped unless you pass `includeFoldersWithOwnNamespace`. `update_folder`
  only sets the folder's value for items created there later — it moves nothing.
- **From C++, include another FC or FB by its tree path** —
  `#include "Pou/Fb/<tree folder>/Belt/Belt.h"` (no `<tree folder>/` at the top of the
  tree). `#include "Belt/Belt.h"` also works while no other FC or FB has the short name
  `Belt`; a bare `#include "Belt.h"` is the old form and the build warns about it.
- **`move_to_folder` moves a C++ FC or FB's folder on disk**, so a tree-path `#include` of it
  in other C++ files no longer resolves — fix those includes after the move.
- From outside the namespace, call it by the qualified name (`Conveyor.Belt` as a box
  `function` or a variable `dataType`). Inside a POU of the same namespace the bare `Belt`
  works too. A parent namespace is not opened: inside `Conveyor.Motor`, `Belt` from
  `Conveyor` still needs `Conveyor.Belt`.

## USING — short names from another namespace

- **A POU's USING list opens other namespaces to it** — `add_pou` or `update_pou` with
  `usingNamespaces: ["Conveyor", "Redundancy"]`, and that POU's ladder, variables and C++
  can write `Belt` or `State#Active`. Only direct members open: `Conveyor` doesn't open
  `Conveyor.Inner`. `list_pous` shows a POU's list; the project-wide list is the
  `usingNamespaces` key of `/info` in `update_object_data`.
- **What you write is what is saved.** Ladder, variable and DUT tools store `Belt` as `Belt`
  and `Conveyor.Belt` as `Conveyor.Belt`, and reads give back the same text. A short name
  depends on the USING list of the place it is written in: if a later change hides it, the
  text stays and the build or code check reports it.
- **`update_pou` replaces the whole list** — send every namespace you want kept; `[]`
  removes them all, and omitting the field leaves it alone. It also takes `namespace`
  (same as `rename_pou`) and `description`, and `before` sent back undoes the call.
- **Removing one can break C++ source** that relied on it; the response lists those spots
  in `notices` (file and line) and still applies. A namespace nothing in the project uses
  comes back in `warnings`. A malformed entry is `namespace.invalid` and nothing changes.
- **When a name isn't found, read the message.** If it lives in a namespace this POU
  doesn't open, the error names that namespace and the qualified form — write that, or add
  the namespace with `update_pou`. Two opened namespaces with the same name answer with
  every candidate; qualify the one you mean.
- DUTs have no USING; `usingNamespaces` on `add_dut`·`update_dut` is `params.invalid`.
- **In C++, USING does not enforce the no-shadowing rule** that ladder and variables follow
  — a C++ local can still hide a name it opens. See the manual's namespace page for the
  exact scope.

## A program can call another program

**A PRG that is not in any task can be called from another PRG** — never from an FC or FB
(build error `EMD02247`), and never one that a task already runs (`EMD02248`, raised on both
the call and the task so fixing either side clears it). `list_pous` marks every PRG with
`inTask`; pick a callee whose `inTask` is `false`, or take it out of its task first.

- **A called PRG takes parameters from its own variable table.** Its `INPUT`, `IN_OUT` and
  `OUTPUT` rows become the pins of the call, exactly as for an FC; there is no instance. A PRG
  with an `IN_OUT` cannot go into a task at all.
- **From ladder**, the call is a box whose `function` is the PRG name (see `references/ld.md`).
- **From C++**, `#include "Pou/Prg/<Name>/<Name>.h"` (with the project-tree folder before
  `<Name>` when the PRG sits in one) and call `<Name>(inputs…, in-outs…, outputs…)`. The include
  is what links the two — without it the build does not know about the call. A fault in the
  called PRG arrives as a thrown `mulin::exception`.
- **The called PRG keeps its own variables between scans.** It is still one program with one
  set of variables, not a fresh copy per call — two callers share it.
- **A PRG that is never called and in no task is flagged in the project tree.** That is the
  only thing marking dead programs; the build does not.

## The variable table belongs to a POU

**With `scope: "pou"`, `list_variables` looks up a POU by name, and only a POU.** Ask it for the parameter
names of a ladder box and it answers `pou.not_found` — the box's function name isn't a POU.
Read that error carefully rather than as "the POU is missing": **its message lists the POUs
that do exist**, which usually settles what went wrong in one look.
