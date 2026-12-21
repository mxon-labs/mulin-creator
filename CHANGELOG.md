# Changelog

*한국어: [CHANGELOG.ko.md](CHANGELOG.ko.md)*

The plugin and MuLiN Creator ship on separate channels — Creator arrives as a product
release, this plugin is pulled from this repository — so upgrading one leaves the other
where it was. Every entry below names the Creator it needs.

To see the pair you are actually running, call the `list_creator_instances` tool (or ask
the AI which Creator it is connected to): it shows this plugin's version, the Creator
version its tool list came from, and the version of every Creator window. If your Creator
is older than an entry requires, you have two moves: upgrade Creator, or check out the
plugin version that matches it (`git checkout v0.1.0`).

## 0.3.1 — 2026-12-21

**Requires MuLiN Creator TBD (the release that adds program calls, namespaces on global variable
tables and the `.mcproj` project file)** — with an older Creator the AI's advice below does not
match what Creator does: names come back qualified, global variables refuse a namespace, and a
program box is not a call.

### Added

- The AI can call one program from another: it places a box named after a program that is not
  in a task, reads such boxes back by that name, and sees in the program list which programs a
  task already runs, so it does not pick one that cannot be called.
- The AI can put global variables in a namespace by putting them in a global variable table that
  has one, and it uses the full name in ladder operands and live values.

### Changed

- Names are saved the way the AI typed them. A short name stays short instead of being rewritten
  to its qualified form, so the AI no longer reads back a name it did not write.
- The `Global` variable table is no longer special: the AI handles a project where it was renamed
  or deleted, and asks you to create a table when a project has none.
- The AI opens and attaches projects saved as `.mcproj` files, as well as the older `.mdp` files.

## 0.3.0 — 2026-12-03

**Requires MuLiN Creator TBD (the release that adds the menu, file dialog, screenshot, C++
editor and library tools)** — with an older Creator everything from 0.2.0 still works, and the tools added
below answer that this Creator does not have them.

### Added

- The AI can run main menu and project tree right-click menu items, so work that only had a menu
  entry no longer needs you at the mouse. Items that talk to the device go through a separate
  tool, so the AI asks before they run.
- When a step needs a file or folder, the AI gives the path itself — no file picker opens on your
  screen. If it gave none, the picker is cancelled and the AI is told what was asked.
- The AI can read and fill the docked panels (project browser, messages, watch list and others)
  and widgets on every page, not just the editors it could reach before.
- The AI can take a screenshot of the Creator window, a page, a panel or a dialog — the C++
  editor included — even while Creator is behind other windows.
- The AI can type, move the cursor and run editor commands in the C++ editor the way you would,
  so it can check completion, parameter hints and diagnostics as they appear. It never touches
  your clipboard, and never moves your keyboard focus while you are typing elsewhere.
- The AI can work with libraries: list the packages installed on this PC, install and uninstall
  them, and add, change and remove a project's library references. Function blocks, functions
  and data types that come from a library are marked as such. Asking to read or change a library
  function block or function, or to change a library data type, now explains why it can't and
  points to the library's document page.
- In a library project the AI can set the package's name, version, author and platforms, choose
  which items are published, and tell the test app apart from the library — test app pages
  carry `/testApp` in their path.
- Calling a private method from outside its function block is reported as soon as the AI places
  the box, not only when the package is exported.
- The AI can put function blocks, functions and data types in namespaces, move them between
  namespaces, and set the namespaces a POU or the whole project opens for short names. Ladder,
  variables and C++ code follow the move; a function block, function or data type in a library
  can't be moved.
- The AI can read and change the redundancy setting that lets your program request a switchover
  with `Redundancy.Switchover`.
- The AI can create folders in the project browser and move POUs, data types, global variable
  tables and whole folders between them — before, everything it made stayed at the top of the tree.
  It can also set a folder's namespace properties and move everything in a folder into a namespace
  in one step, which a single undo reverses.

### Changed

- The AI knows the renamed system variables: `Controller.Running`, `Project.Name` and
  `Main.ExecutionCount` instead of `System.Status.Running`, `System.Project.Name` and
  `System.Tasks.Main.ExecutionCount`, and it reads a communication item's state from the
  variable named after it (`ModbusTcpClient1.Connected`, `EtherCAT.Slaves[1].AlState`). Needs
  the Creator that adds those variables; with an older Creator the AI's names will not resolve.

## 0.2.0 — 2026-11-04

**Requires MuLiN Creator TBD (the release that adds the status bar connection display and
`read_output`)** — with an older Creator the AI can still attach windows by project, but the status
bar shows nothing, a call made right after Creator starts can still close it, and the tools added
below answer that this Creator does not have them.

### Added

- With several Creator windows open, tell the AI which project to work in and it attaches that
  window. A session can attach more than one window — to copy from project A into project B, for
  instance — and then every call names its window, so an edit meant for B never lands in A.
- Several AI sessions can work in the same Creator window at once, such as one editing and one
  watching values.
- The AI can start a Creator of its own and close it again, so a start-work-close cycle runs
  without anyone at the keyboard. Dialogs already open in a newly started window are reported to
  you instead of being answered.
- Creator's status bar shows "MCP connected" while AI sessions are attached to that window;
  hovering lists each client.
- The AI can read any output pane — build errors, compiler output, the runtime console and search
  results — with `read_output`.
- The AI can look up an instruction before placing it (`get_instruction`): its pins in order, the
  types each pin accepts, and whether your device supports it.
- Device status tells the AI the device model and Runtime version, the fault code and message when
  the PLC stopped on a fault, and why the last connection attempt failed.
- The AI can add many variables of different types in one call, insert up to 1024 networks at
  once, and read a whole array without naming each element.
- The AI reads and writes TIME, DATE, time-of-day, enumeration and CHAR values in the notation the
  watch window uses, and NaN or infinity in REAL values comes back exactly as the device holds it.
- Build errors tell the AI which POU, network and variable they point to.
- The AI can read, fill and clear Creator's watch windows (Watch List 1–4), so values it wants you
  to keep an eye on show up on your screen. Its additions and removals undo with Ctrl+Z in that
  watch window.
- When your Creator is a different version from the one this plugin's tool list came from, the AI
  is told so, instead of finding out when a tool is missing.

### Changed

- When a window the AI was working in closes, it tells you and stops instead of moving on to
  another window.
- Opening a project that is already open in that window succeeds instead of failing.
- Starting or stopping the PLC answers once the device has actually changed state, not with the
  state from just before.
- Arguments and fields named `kind` are renamed after what they mean: `pouType` (`list_pous`,
  `add_pou`, `delete_pou`), `dutType` (`list_duts`, `get_dut`, `add_dut`), `matchType`
  (`search_manual` results) and `type` (`list_bookmarks` entries). Saved prompts or scripts that
  pass `kind` must use the new names.
- CONCAT's extra inputs are named IN3, IN4… like those of the other boxes that take more inputs,
  instead of S1, S2…. Projects saved with the old names keep their values when opened, but tool
  calls and saved prompts or scripts that name S1, S2… are now refused and must use IN3, IN4….
- A task interval and a watchdog time are now a whole number with a unit — `interval` with
  `intervalUnit` and `time` with `timeUnit` (`ms` or `us`) — in `add_task`, `list_tasks` and the
  `/tasks/<name>/trigger` and `/tasks/<name>/watchdog` object data, in place of `intervalMs` and
  `timeMs`. On a Linux device both can be set in microseconds from 100 µs; a Windows device takes
  milliseconds only. Saved prompts or scripts that pass `intervalMs` or `timeMs` must use the new names.

### Fixed

- After "Save As", the AI could end up working in the wrong window with several windows open.
- A tool call made right after Creator started could close Creator; it now waits until Creator
  is ready.
- Adding a CHAR or WCHAR array reported a failure yet left the variable behind, or quietly created
  a different type. It is now refused before anything is added — use STRING or WSTRING instead.
- For an instruction that has both a return value and outputs, `get_instruction` listed the outputs
  before the return value, the reverse of the pins on the placed box.
- Writing a whole array into a MOVE or SIZE_OF box was reported as an error although the program
  builds and runs.
- When starting the simulator failed on a build error, the AI was told the download failed; it now
  gets the build errors.
- Writing an enumeration value whose member name has an underscore, such as `S_RUN`, wrote an empty
  value instead.
- `add_dut` and `update_dut` took an array range on a typedef, which the generated code then
  dropped, so variables of that type held a single value. A non-empty `array` on a typedef is now
  refused, as on the Creator screen — to get an array of a typedef, give the variable or struct
  member the array instead. `update_dut` with an empty `array` now turns off such an array left in
  an older file; it used to be refused.
- When Creator raised a dialog in the middle of a call — opening a redundancy project with no
  secondary controller, for instance — that call and every call after it hung until the client
  gave up (30 minutes). The call now returns within a couple of seconds with `creator.busy` and the dialog's buttons.
  Opening such a project no longer raises the dialog at all; the result warns instead.

### Removed

- `use_creator_instance` — `attach_creator` takes its place.
- `read_console` — `read_output` takes its place.
- `navigate_history`.

## 0.1.4 — 2026-10-31

**Requires a Creator 1.0.3 build from 2026-10-30 or later** — earlier builds have no Virtual IP
settings and no user global variable tables.

### Added

- The AI can set up redundancy Virtual IP: the one address the pair shares so HMIs reach
  whichever device is Active, and the option to connect Creator through it. In that mode a
  download reaches the Active device only, and the AI tells you the Standby keeps its old program.
- The AI can work with user global variable tables — list, add, change and remove variables in
  a table you name, and open a table as a page.
- The AI knows the wider counter and timer boxes (`CTU_DINT`, `TON_LTIME` and the like) and
  picks one when a value outgrows INT or TIME.

### Changed

- `RETURN` is now allowed in a program, and the AI uses it to skip the rest of that program
  instead of jumping to a label at the end.
- Variable names the AI writes into ladder take the case they were declared in, the same way
  the editor's autocomplete does, even when you name them in another case.

## 0.1.3 — 2026-09-28

**Requires a Creator 1.0.2 build from 2026-09-18 or later** — if your Creator is older than
this plugin's tool list, the AI tells you which tool it lacks.

### Changed

- You can start Claude before Creator. The tools are there from the start; if Creator isn't
  running yet the AI asks you to start it, and the next call just works — no reconnecting.
- Closing and reopening Creator no longer breaks the session. Reopen the same project and the
  AI carries on where it was.
- With several Creator windows open, the AI works in the one with your project. If it can't
  tell which, it asks you instead of guessing.
- If a Creator window is older than this plugin and lacks a tool, you are told so plainly.

### Removed

- The `check-mcp` skill. The connection no longer needs diagnosing; to see what the AI is
  connected to, ask it (it uses `list_creator_instances`).

## 0.1.2 — 2026-09-28

**Requires a Creator 1.0.2 build from 2026-09-18 or later** — earlier 1.0.2 builds have no
`inv`, `end` or `jumpn` ladder elements and reject them.

### Added

- Ladder has three more elements, and the guide now covers them. `inv` inverts the power flow
  at that point (Siemens `NOT`). `jumpn` is `jump` with the condition reversed — it jumps when
  the rung is FALSE (Siemens `JMPN`). `end` ends the current task cycle, so the programs after
  it in the same task do not run this cycle (Omron NJ/NX `End`). `inv` and `end` have no fields
  to set.
- The guide now says where each exit element belongs: `end` only in a program, `return` only in
  a function or function block. Placing either in the wrong kind of POU is accepted when you
  write it and reported by the build. `end` is not a way to leave one program early — it stops
  the rest of the task cycle as well.

## 0.1.1 — 2026-09-12

**Requires a Creator 1.0.2 build from 2026-09-12 or later** — earlier 1.0.2 builds have no
simulation tools and still report the old status fields.

### Added

- Run your project without a device. `start_simulation` starts the simulator, connects,
  builds, transfers and begins monitoring — one call does all of it, so you no longer connect,
  build and download separately. `stop_simulation` shuts it down. Both take minutes on the
  first run because the first simulator build is a clean one; later runs are incremental.
- Once simulation is running, monitoring is already on, so you can watch and write variable
  values straight away. To try a ladder change, stop and start again.

### Changed

- **The status fields changed shape, and old field names are gone.** Creator status and device
  status were mixed in one object: `connecting` and `monitoring` describe Creator, while
  `primaryConnected` and `secondaryConnected` named redundancy slots even in projects that have
  no redundancy — and in simulation, where redundancy is switched off entirely. They are now
  separate. Creator status carries `attachedTo` (nothing, a device, or the simulator),
  `monitoring` and `monitoringEdit`; each device carries a single `state` of `disconnected`,
  `connecting` or `connected`. `slot` and `role` appear only in redundancy projects rather than
  being faked as `false` elsewhere. Start a new session after upgrading so your client picks up
  the new tool definitions.
- Asking to download to a device while simulation is running now says so, and points at
  `start_simulation`, instead of reporting that you are not online — which sent you off to
  connect a device that simulation does not use.
- While simulation is starting or stopping, Creator shows a wait window and stays blocked until
  it finishes, rather than releasing after ten seconds. It used to hand the window back in the
  middle of the build, where pressing the simulation, build or download button could corrupt the
  build that was still running.
- The Creator operating guide now reads only the part it needs for what you are doing, instead
  of loading the whole thing every time — the same request now costs fewer tokens.

### Fixed

- Ladder edits made through the guide were refused while box edits went through. The guide
  named the wrong field for pointing at a contact or coil, and steered away from the element
  id that a read hands back. It now names the field the tools accept and uses that id.
- The guide did not say that `delete_pou` answers its own confirmation dialog, or that
  deleting a C++ POU removes its source folder with no way back. It now says both, before
  you call it.
- A malformed address or initial value on a variable was described as accepted. It is
  dropped instead, and the build does not catch it — the variable ends up bound to nothing
  and the device does not drive the I/O you expected. The guide now tells you to read back
  what was actually stored.
- Reading project settings was described backwards: leaving out `depth` returns the whole
  tree, not a list of child names. The guide now says how to ask for either.

## 0.1.0 — 2026-09-11

**Requires a Creator 1.0.2 build that reports the `instance` field** — the version number
alone does not tell you: 1.0.2 builds from before this change do not carry it.

### Added

- First release. An AI client can open your projects and work through POUs, ladder networks,
  variables and tasks, then build and download to a device.
- Claude Code and Codex both install it from this repository. Register the marketplace, then
  add the plugin, and the tools and both skills arrive together.
- The bridge waits up to 30 minutes for a Creator window to appear and attaches to the first
  one it finds, so the order you start things in does not matter. Restarting Creator
  mid-session needs no action either — the next tool call reconnects on its own.
- `list_creator_instances` and `use_creator_instance` show every Creator window the bridge
  can detect and switch which one the session talks to without restarting, including a
  window still stuck behind a dialog.
- Every tool response names the Creator instance (port, pid) that answered it. If the window
  this session was talking to closed and a different one started answering in its place, the
  call fails with `creator.instance_changed` rather than writing to the wrong window.
- `mulin-creator:check-mcp` reports the plugin version and the Creator versions side by side,
  so you can tell at a glance whether the two are a matching set.
- `mulin-creator:engineering` carries the operating sequence — what a ladder actually is,
  what to do when a dialog blocks a call, and where this tool set gets stuck.
