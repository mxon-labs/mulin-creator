# Menus, file dialogs, docks and screenshots

These tools reach the parts of Creator that only a person used to reach: the main menu, the
project tree's right-click menu, file pickers, docked panels and the screen itself.

## Menus

- **Prefer the dedicated tool.** An item that has one carries its name in `tool`
  (`list_menu_items`). A menu item is for what no other tool does.
- **Take the path from `list_menu_items` every time.** It is the on-screen text, so it changes
  with Creator's UI language — a path you remember from another session may not exist here.
- **`choose_menu_item` answers before the item runs.** The work happens right after the
  response. If it raises a dialog, the next call gets `creator.busy` — continue with
  `list_dialogs`. **Never choose the same item again because nothing seems to have
  changed yet;** read the state instead, or it runs twice.
- **`choose_device_menu_item` talks to the device.** The same rule as `download_to_device`
  applies: if the user hasn't directed it on the spot, **ask first.**
- **`menu.focus_dependent` is not something to work around.** Those items act on whatever the
  person's keyboard focus is on, so the tool can't know their target. Use the dedicated tool, or
  tell the user.

## File dialogs

A file or folder picker never opens for the AI — it is answered from a queue, or cancelled.

- **Put the answer in with `answer_file_dialog` right before the call that opens the
  picker,** after every other field is filled. Any other write call in between drops it.
- **A missing answer cancels silently.** The call that hit the picker still succeeds; read
  `fileDialogsCancelled` in its response (or `fileDialog.lastCancelled` in
  `get_creator_status`) before you report that a file was opened or saved.
- **A save answer overwrites without asking.** If the file exists and the user didn't name it,
  ask first.

## Docks and screenshots

- A hidden dock (`visible: false`) can be read but not written. Turn it on from the View menu
  with `choose_menu_item` — don't report it as missing.
- `capture_screen` never brings anything forward. A page in a background tab is
  `capture.target_not_shown`; bring it forward with `open_page {focus: true}` first. The image
  shows the user's project as it is on screen — don't send it anywhere the user didn't ask for.
