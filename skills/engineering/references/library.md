# Libraries

A **library package** (`.mlz`) bundles function blocks, functions and data types that other
projects reference. Three places hold library state, and the tools keep them apart:

| Where | Tools | Scope |
|---|---|---|
| The repository — packages installed on this PC | `list_installed_libraries` · `install_library` · `uninstall_library` | **The whole PC**, every project |
| The project's references | `list_library_references` · `add_library_reference` · `update_library_reference` · `remove_library_reference` | The open project — saved with it |
| A library project's own contents | `set_library_public` · `get_object_data`/`update_object_data` at `/library` · `export_library_package` | The library being authored |

## Referenced items are read-only

- **What a referenced library brings in is a body-less item.** `list_pous` and `list_duts` mark
  it with `library{name, version}`. Reading or changing its ladder, C++ or variables rejects
  with `pou.library_readonly`, changing the data type with `dut.library_readonly` — the
  package carries no body to read. **Pins, methods and help live on the document page
  `/library/<name>`,** or in `list_installed_libraries` with `name` and `version`.
- **Placing it is what you can do.** Put its function blocks and functions into ladder and
  declare variables of its types like any other.

## References

- **`add_library_reference` accepts a reference it can't use.** An incompatible package or a
  name clash is attached anyway and reported in `state` (`linked` is the only usable one) and
  `message`. Read them before you build — fix it with another version or remove it.
- **An indirect reference can't be changed directly.** A library pulled in by another one
  rejects with `library.reference_indirect`; change or remove what `requiredBy` names.
- **Reference changes are project edits.** Call `save_project` afterwards.

## The repository is shared

- **`uninstall_library` breaks every project that references that version, not just this
  one.** They turn `missing` and stop building until it is installed again. If the user
  didn't ask for it on the spot, **ask first.** To stop using a library in this project,
  `remove_library_reference` is the tool.
- **`install_library` won't replace an installed version unless told to.** An identical
  name and version rejects with `library.already_installed`; pass `replace: true` only when
  the user means to overwrite it.

## Authoring a library project

- **Two areas, two path prefixes.** A library project holds the library itself and a test
  app that exercises it. Everything in the test app carries `/testApp` in front of its page
  path and tree key (`/testApp/pou/prg/Main`, `/testApp/dut/struct/TCfg`); the library side
  has none. The test app's items never go into the package.
- **Nothing is packaged until you mark it public.** `export_library_package` fails with
  "Nothing to package" otherwise. Mark function blocks, functions and data types with
  `set_library_public`; data types used on a public item's pins are published on their own
  (`autoPublic`) and need no marking.
- **The package's name, version and platforms are settings,** at `/library` in
  `get_object_data` (read it with `schema: true` first — the version needs three parts).
- **A private method is callable only inside its own function block.** Calling it from
  anywhere else comes back in the ladder tool's `errors` right away (`EMD02231`), not just at
  export time.
- **`export_library_package` builds every selected platform** — it can take minutes. Don't
  call it again because it seems slow.
