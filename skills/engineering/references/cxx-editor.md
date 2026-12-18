# The C++ editor

`type_cxx_editor`, `select_cxx_editor` and `run_cxx_editor_action` act on the C++ editor the
way a person's keys and mouse do — completion pops up, brackets close, and the edit lands on the
editor's own undo stack.

- **To change the text, use `set_cxx_text`.** These tools are for what only keys show:
  completion, parameter hints, diagnostics while typing, formatting. Read the result with
  `get_cxx_text`.
- **The user may be looking at this editor.** Typing goes in at the current cursor. Read
  `get_cxx_editor_state` first and place the cursor with `select_cxx_editor` — don't type into
  a spot you haven't checked.
- **The clipboard is off limits.** Cut, copy and paste — as actions or as keys — are refused
  with `cxx.clipboard_blocked`, because they would read or replace what the user copied. Don't
  look for another key that does the same; move text with `get_cxx_text`/`set_cxx_text`.
- **Some keys go to Creator, not the editor.** A global shortcut such as Ctrl+S is handed to
  Creator as if the person pressed it (`handedToApp: true`) — Ctrl+S saves the project. A key
  refused with `cxx.use_menu_tool` names the menu tool and item to use instead.
- **Non-ASCII text skips the keys.** Korean and other non-ASCII text is inserted directly
  (`insertedWithoutKeys: true`), not through an input method. Don't tell the user the IME was
  exercised.
- **`settled: false` means the screen was still moving.** Call `get_cxx_editor_state` again
  before reading completion items or diagnostics.
- **Zoom actions change the user's own zoom setting.** Don't use them unless the user asked.
