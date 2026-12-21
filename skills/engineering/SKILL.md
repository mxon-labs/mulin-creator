---
name: engineering
description: "Use when operating MuLiN Creator via MCP tools: the sequence for opening a project, editing POUs/ladder/variables/tasks, building, and downloading to a device, plus where this tool set actually gets stuck. Read before touching ladder, or when a tool rejects with creator.busy."
---

# Operating MuLiN Creator

These tools operate a running Creator window **the same way a person operates the GUI.**
They pass through the same widgets, the same undo stack, and the same validation, so they
hit exactly what a person hits — dialogs pop up, editing is blocked while monitoring, and
unsaved work disappears.

**The tool descriptions and error responses are the source of truth for arguments and
error codes.** This document covers only the **sequence and risks** that those don't.

## Getting started

1. `get_creator_status` — which window, whether a project is open, whether monitoring is
   active. **Whenever you feel stuck, come back here.**
2. `open_project` or `create_project`
3. `list_pous` → `open_page` (path form `/pou/prg|fc|fb/<name>`) — **some tools only work
   while the editor is open.** This is the setup step before touching ladder or adding
   variables.
4. Make the change → **`save_project`**

`get_project_status` answers "is it open, has it been modified, what project is this"
(identity); `get_object_data` answers "what is it set to" (a value reached by path) —
don't confuse the two.

## Where this actually gets stuck

**Monitoring.** Ladder edits are rejected while monitoring is active. Call
`stop_monitoring` first, and **do not forget `start_monitoring` afterwards** — the user was
watching that screen.

**Time.** `build_project` and `download_to_device` don't respond until they finish — on
the order of minutes. Calling them again because they seem slow just runs the same job
twice.

**The device.** `download_to_device`, `start_plc`, `stop_plc`, `reset_plc`, and
`choose_device_menu_item` **change real equipment.** If the user hasn't directed it on the spot, **ask first.** A download to
a device that is running is refused, not half-applied; the irreversible moment is the other
side — **a successful download can put the device into RUN by itself**, and a running PLC
moves physical outputs.

**Deleting a POU.** `delete_pou` answers its own confirmation dialog — nobody gets a second
look. For a C++ POU it takes its C++ folder (`Cxx/<Prg|Fb|Fc>/<tree folder>/<short name>/`) with it, hand-written `.cpp`/`.h`
included, and **these tools have no way to put it back.** If the user didn't ask for it on
the spot, **ask first** (`references/pou.md`).

**Closing a page.** `close_page` is a **commit, not a discard** — it writes that page's
content into the model without asking. Reaching for it to throw an edit away produces the
opposite of what you wanted.

**Dialogs.** A `creator.busy` rejection means one is open — see "When a dialog blocks
you" below.

## Rules you must follow

- **Call `save_project`.** Writes made through this contract only reach the window's
  in-memory model.
- **Don't invent paths or names.** Get them from `list_pages`, `list_pous`, `list_duts`,
  `list_variables`, `list_instructions`. A nonexistent instruction name isn't rejected
  when you put it into ladder — it blows up at build time instead. If you're not sure, use
  `get_instruction` (pins) or `search_manual`/`read_manual` (the manual page).
- **Before writing, read `get_object_data` once with `schema: true`.** There's no other
  way to learn the range (`min`/`max`) and the allowed enum values (`options[].value`) —
  guessing from the header data type gets it wrong (task priority looks like it caps at
  255 from the data type alone, but the real limit is 31).
- **Expand `error.detail.errors[]` on failure.** The top-level
  code is generic — `data.invalid`, `dut.invalid`, `data.invalid_value` (wrong value, not
  shape — an unknown enum member, a bad IPv4/version string) — the real reason is collected
  per-path in that array.
- **Don't add fields you don't recognize.** Ladder and DUT tools reject any field outside
  the allowed list with `params.invalid` — this is so a typo can't silently succeed.
  Writing back exactly what you read is always safe.
- **Omitting a key and giving an empty string mean different things.** Omitting means
  "leave it as is"; an empty string means **"clear it"** (for label, comment, initial
  value, address, parameter value). Two exceptions — `dataType` and `array` can't be
  cleared with an empty string and are rejected instead, and an enum member's `value`
  isn't cleared but renumbered to one past the highest value among the members before it
  (so 0 for the first member).
- **Read the response's `warnings`.** This contract reports several kinds of bad input as
  a warning rather than a rejection, so a call that reports success can still be wrong.
- **An FC, FB or DUT can live in a namespace; its name is then the qualified one.**
  `list_pous`·`list_duts` return `Conveyor.Belt` with `namespace: "Conveyor"` — pass that
  qualified `name` to every other tool (page paths, `pou`, `dataType`, ladder `function`).
  The bare `Belt` is only visible inside a POU of the same namespace, or one whose USING
  list opens it (`update_pou`, see `references/pou.md`). A PRG has no namespace. A global
  variable takes its namespace from its table — see `references/variable.md`.
- **One call is one unit.** Even when a call spans several nodes or members, if any one of
  them fails validation **nothing at all is written** — nothing is left half-changed.
  Failure doesn't stop at the first item either; it is collected per path, so read the
  whole array.
- **Assume a write can't be undone — `before` is the way back.** Most of these tools don't
  reach the undo stack (`update_object_data`, the DUT tools, and the POU and task tools
  among them), so **never tell the user Ctrl+Z will bring it back.** A successful response
  hands you the prior value as `before`, and sending it back is the only way to revert.
  **Its shape, and which tool you send it back to, differ per target — the reference file
  for that target says both.** For `update_object_data` it arrives as
  `changed[] = {path, before, after}`, one entry per key that changed, next to `unchanged`
  — the keys that already held the value you sent, which is not a rejection. **Ladder is
  the one group that does reach the undo stack** — `*_ld_*` writes carry no `before` at
  all, because Ctrl+Z is the way back there (`references/ld.md`).

## When a dialog blocks you

Tools already drive every dialog they know about, so a normal MCP-only session rarely sees
one. When one does appear, every call rejects with `creator.busy` until it is answered.

1. `list_dialogs` — what is open and what it is asking.
2. `set_dialog_field` / `click_dialog_button` — answer it.
3. Retry the original call; it now proceeds.

If `creator.busy` carries `detail.started: true`, the call itself raised the dialog: the work
already began and is paused beneath it, and answering lets it finish. Do **not** retry
then — query the state instead (`get_project_status`, `list_pous` …), or it runs twice.

A window that `start_creator` just opened may already show one (a crash-recovery prompt,
for instance) — its result lists them. They are the user's decisions; report them, and
answer only what the user told you to.

## Connection

This session **attaches** Creator windows. With exactly one window running, the first call
attaches it. Otherwise:

- **The user named a project** → `attach_creator` with it. Never pick a window yourself.
- **The task needs a Creator of its own** → `start_creator`, and `close_creator` when done.
  Never start Creator from a shell — the window would not be attached.
- **Two or more windows attached** (copying from project A into B, say) → every call needs
  `window`. Missing it fails instead of editing the wrong project — add it, don't guess.
- **Another project is open in the window** → it may be the user's other work. Do not close
  it; attach or start another window.

Other sessions may use the same window at the same time. When a call comes back with one of
these, do exactly what it says:

- `creator.not_running` — ask the user to start Creator, or `start_creator` if the task fits.
- `creator.target_ambiguous` — attach by the project the user named, or show the candidates and ask.
- `creator.window_gone` — the window closed. Do not move to another one on your own.
- `creator.connection_lost` — the result is unknown. Read the state before sending again.
- `creator.tool_unsupported` — that Creator is older than this plugin's tool list. Tell the user.

`list_creator_instances` shows the attached windows and every window found, with versions.

## Where the rest of this lives

This file is the whole of what always applies. Everything else is loaded on demand —
**read the file before the first call in that group, not after it fails.**

| Before you | Read | What skipping it costs |
|---|---|---|
| do anything with pages — always, once per session | `references/pages.md` | You guess a path, or hand the user a key instead of a name. |
| touch a POU or a tree folder (`*_pou*`, `*_folder*`) | `references/pou.md` | You ask the wrong tool for a box's pins and misread `pou.not_found`. |
| declare or read a variable (`*_variable*`, `*_watched_values`, `*_watch_list`) | `references/variable.md` | You report a pulse as absent that the sampling period simply never saw. |
| call any `*_ld_*` tool | `references/ld.md` | A bad layout gets accepted here and fails at build time. |
| call any `*_dut*` tool | `references/dut.md` | You send `before` to a tool that rejects half its fields. |
| call `get_object_data`/`update_object_data` | `references/settings.md` | You write the switch and its settings in one call and get `data.unavailable`. |
| touch a task (`*_task*`, `*_prg_*task`) | `references/tasks.md` | You hunt for one tool that does structure and values at once. |
| build, download, or touch the device (`build_project`, `*_to_device`, `*connect_device`, `*_device_status`, `*_plc`, `*_monitoring`, `*_simulation`) | `references/device.md` | You act on equipment without establishing which equipment it is. |
| use a menu, a file picker, a dock or a screenshot (`*menu_item*`, `list_tree_nodes`, `answer_file_dialog`, `list_docks`, `capture_screen`) | `references/menus.md` | You run a menu item twice, or report a file saved that was never written. |
| touch a library (`*_librar*`), or meet `library{}` on a POU or DUT | `references/library.md` | You uninstall a package other projects still reference. |
| call any `*_cxx_editor*` tool | `references/cxx-editor.md` | You type over the user's cursor, or hunt for a way around the blocked clipboard. |
