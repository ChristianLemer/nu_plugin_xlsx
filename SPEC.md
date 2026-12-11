# nu_plugin_xlsx — Design Spec

## Purpose

A Nushell plugin for writing Excel (.xlsx) files.
`from xlsx` exists in core (reading); core has no `to xlsx` (writing).

### Prior art

One other plugin covers this ground: [`nu_plugin_to_xlsx`](https://github.com/eggcaker/nu_plugin_to_xlsx)
(v0.5.0, MIT). It declares the same command name, `to xlsx`, so registering both conflicts.

| | `nu_plugin_to_xlsx` 0.5.0 | this plugin |
| --- | --- | --- |
| Output | writes the file itself — `path` is a required argument, returns `Nothing` | emits binary into the pipeline |
| Excel Table | plain cells only | real Table object, auto-filter, banded rows, autofit |
| Nushell target | `nu-plugin ^0.110.0` | pinned to the release's `+nu-` metadata |
| Tests | none | round-trip via `calamine` |

The output model is the substantive difference, and it is a design choice rather than a gap.
`ls | to xlsx Files.xlsx` has an effect and returns nothing; `ls | to xlsx | save files.xlsx` is
composable — the binary can go to `http post`, be hashed, or be streamed. That is the
`to csv` / `to json` convention, and Design principle 1 below.

## Scope

### v0.1 — Write

Ship `to xlsx` first. This is the missing capability.

### Current scope: publishing data

`to xlsx` covers what its own use calls for: publishing Nushell data in Excel
format. That means the type mapping, the date format, autofit, and a real Excel
Table with its auto-filter — whatever makes the data legible once it arrives.

It does not write formulas, charts, conditional formatting, data validation or
print layout. That is not a technical limit: `rust_xlsxwriter` implements most
of Excel, `write_formula` included. It is the current scope, drawn around the
only scenarios this project has to design and test against. A feature built
with no real case behind it is guessed rather than designed, and can be tested
against nothing but itself.

**The scope grows from scenarios.** Someone who needs a formula or a chart is
the scenario that feature is missing. The way in is an issue describing the
file they need — what it has to show, and who has to read it — rather than the
option they have in mind: a described file leaves the design open, and gives
the implementation something to be tested against. Given such a scenario, the
extension is designed with the person who brought it, and implemented here.

A likely first case is a live totals row. An Excel Table can carry one —
`TableColumn::set_total_function` writes `=SUBTOTAL(109,…)` — and it
recomputes when the reader filters or edits, which a total computed in the
pipeline cannot do. It is exactly the kind of request this section invites.

### Future — Read (conditional)

If [nushell#16711](https://github.com/nushell/nushell/issues/16711) lands and `from xlsx` is removed from core, this plugin may absorb it. Until then, `from xlsx` is out of scope.

## Dependencies

| Crate                                          | Version           | Purpose                              |
| ---------------------------------------------- | ----------------- | ------------------------------------ |
| `nu-plugin`                                    | pinned exactly    | Nushell plugin protocol              |
| `nu-protocol`                                  | pinned exactly    | Nushell types (`Value`, `Span`, etc) |
| `rust_xlsxwriter` (features: `chrono`, `zmij`) | `0.99`            | Write .xlsx files                    |
| `chrono`                                       | `0.4`             | Date/time mapping                    |

The two `nu-*` crates are pinned to an exact version (`=0.115.1`, not `0.115`)
**in a release**, because that version *is* the plugin's compatibility contract
— see [Nushell version compatibility](#nushell-version-compatibility). On
`main` they sit on caret ranges, which still resolve to a single minor and
serve as the default for a local build; the exact pins arrive with the bump
commit that cuts a variant. `Cargo.toml` is the authority for which one; this
table deliberately does not restate it.

## Nushell version compatibility

A plugin binary loads into exactly one Nushell minor. This is not a policy
choice, it is the protocol:

- `nu-plugin-protocol` sets its handshake version from `CARGO_PKG_VERSION` —
  a compile-time constant, not a negotiation.
- `ProtocolInfo::is_compatible_with` caret-matches the higher version against
  the lower. In `0.x`, `^0.114.1` means `>=0.114.1, <0.115.0`.

So a binary built against one minor is refused by another, and no single binary
can serve two.

Whether the refusal names its cause depends on the route in, which is why the
version has to be legible from the outside. Registering a mismatched binary
with `plugin add` fails as `Failed to send plugin call` (or, on older shells,
`nu::shell::io::broken_pipe` / `PluginWrite could not flush`): the plugin
rejects the handshake and exits, and the shell reports the dead pipe, with no
version in sight. Loading the same binary for one session with `nu --plugins`
does name both: `compiled for nushell version 0.113.0, which is not compatible
with version 0.115.1`. Both directions behave the same way, verified 0.113
against 0.115 and back.

The supported minors are listed in `supported-nu.txt`, one per line. CI repins
the tree to each and loads the result into that exact Nushell
(`scripts/test-nu-compat.sh`), so the promise below is checked on every push
rather than asserted.

**Consequence for releases.** The plugin's own semver tracks *this* project; the
Nushell target rides in build metadata: `0.2.1+nu-0.114.1`. One release per
Nushell minor, each pinning `nu-plugin` and `nu-protocol` exactly to the version
its metadata names. `scripts/check-nu-metadata.sh` enforces the match
mechanically, so the claim cannot rot. Supporting a new minor is a patch release
even when the source is unchanged: crates.io ignores build metadata and keeps
one variant per semver, so only a new semver lets it carry the newest minor.
Release mechanics live in [AGENTS.md](AGENTS.md).

**Consequence for source.** A single source tree serves every supported minor —
there is no version-gated code, and adding any would be a regression. Prefer
the constructor helpers (`Type::record()`, `Type::table()`) over raw enum
variants: the helpers keep their signature across minors, the variants do not.
`Type::Record`'s payload changed from `Box<[(String, Type)]>` to
`CollectionColumns<Type>` in 0.114, and `Type::record()` absorbed it.

## Command: `to xlsx`

### Input model

- **Record of tables** (keys = sheet names, values = tables) → multi-sheet workbook. This is the canonical input and the inverse of what `from xlsx` returns.
- **Table** (list of records) → syntactic sugar, wrapped internally as `{ Sheet1: $table }`.

### Output model

Emits **binary data** to the pipeline. Follows Nushell convention for `to *` commands.

By default, each sheet is written as a real Excel Table object (auto-filter, banded rows, structured references).

```nushell
# Single sheet — sugar
ls | to xlsx | save files.xlsx

# Multi-sheet — canonical form
{ Users: $users, Orders: $orders } | to xlsx | save report.xlsx
```

### Empty input

**Current policy: an empty input produces a valid, entirely empty sheet — no
header row, no Excel Table.** This is a deliberate choice, not a fallback; it is
covered by `empty_table_creates_empty_sheet`.

It looks like a limitation because users ask for the header row to survive. It
cannot, and the reason is worth recording — three constraints, each verified
rather than assumed:

1. **Nushell cannot represent a header-only table.** `Value::List` carries only
   its rows; there is no column metadata on the value at any version from
   0.113 to 0.115. `Value::get_type()` *derives* `Type::Table(columns)` by
   inspecting the rows' records, so zero rows yields `list<any>` and the
   columns are gone. `[[a b]; [1 2]] | where a > 99 | columns` returns `[]`.
   The schema is destroyed upstream, before the plugin is reached — no plugin
   API recovers it (`EvaluatedCall` carries a span and arguments, nothing more).
   Note the trap: `[[a b];]` does not parse as an empty table, it parses as
   `list<list<string>>`, i.e. one data row.

2. **Excel forbids a header-only Table.** A `ListObject` with a header row must
   span at least two rows. `rust_xlsxwriter` refuses it (`Table must have at
   least one row`), and that mirrors Excel rather than being cautious: a
   hand-built `ref="A1:B1"` with `headerRowCount=1` opens *Repaired*, with
   `Removed Feature: Table` and `Removed Feature: AutoFilter`. The header cells
   survive as plain cells. Worth knowing: the minimum legal shape reserves the
   extra row in the table's `ref` without writing any cell for it — the sheet's
   `dimension` still stops at the header.

3. **A dataframe would not help.** `NuDataFrame` does carry a schema at zero
   rows, but it cannot cross a plugin boundary: `NuDataFrameCustomValue`
   marks its dataframe field `#[serde(skip)]`, so only a `Uuid` is transported
   and the data stays in the polars plugin's own process cache.

So the schema can only ever come from the caller. **Settled: the command does
not take one.** A `--columns` flag was considered and rejected, because the
caller can already express the same file without it:

```nushell
if ($data | is-empty) { [[a b]; [null null]] } else { $data } | save out.xlsx
```

That writes the headers and a real Excel Table with `ref="A1:B2"` — the header
row plus the reserved row constraint 2 forces on any Table. It is byte for byte
what the flag would have produced, so the flag would only have been sugar, paid
for with a wider command surface and two design forks with no neutral answer.

Where the schema comes from is the caller's business either way; a flag would
merely change the spelling.

### Flags

| Flag           | Type | Default | Description                                  |
| -------------- | ---- | ------- | -------------------------------------------- |
| `--raw` / `-r` | bool | `false` | Write plain cells instead of an Excel Table  |

### Type mapping (Nushell → Excel)

| Nushell type         | Excel cell type | Notes                              |
| -------------------- | --------------- | ---------------------------------- |
| `string`             | Text            |                                    |
| `int`                | Integer         |                                    |
| `float`              | Float           |                                    |
| `bool`               | Boolean         |                                    |
| `date` / `datetime`  | Date            | Format: `yyyy-mm-dd hh:mm:ss`, offset dropped |
| `duration`           | Number          | Seconds as float                   |
| `filesize`           | Number          | Bytes as integer                   |
| `nothing` / `null`   | Empty cell      |                                    |
| `list` / `record`    | String          | Expanded string representation     |

**A datetime keeps its wall-clock time and loses its offset.** An Excel cell has no time
zone, so `14:00+08:00` is written as `14:00`: the time Nushell displays for the value.
Converting to UTC first, as releases up to 0.3.3 did, changed the hour on every `open` →
`save`, because Nushell's `from xlsx` reads a cell as local time
([#37](https://github.com/ChristianLemer/nu_plugin_xlsx/issues/37)). Converting to the
machine's zone instead would make the file depend on where it was written, and would still
shift some dates: `from xlsx` applies the local offset at the Unix epoch, not the one at the
cell's date, so every date whose local offset differs from the 1970 one would move — summer
dates in Brussels, winter dates in London.

What round-trips is therefore the wall-clock time, not the instant: `to xlsx | from xlsx`
hands back the same hour under the reading machine's epoch offset, whatever offset the value
carried. For the same reason, a column whose values carry different offsets is written on
different clocks, and Excel compares those cells as if they shared one. To put a column on
one clock, or to write the wall-clock time of another zone, convert in the pipeline with
`date to-timezone`.

## Command: `from xlsx` (conditional)

Contingent on [nushell#16711](https://github.com/nushell/nushell/issues/16711). If `from xlsx` is removed from core, this plugin would mirror the existing command signature. Returns a record where keys are sheet names and values are tables.

```nushell
open --raw report.xlsx | from xlsx
```

### Flags

| Flag               | Type            | Default | Description                       |
| ------------------ | --------------- | ------- | --------------------------------- |
| `--sheets` / `-s`  | list\<string\>  | all     | Which sheets to read              |
| `--no-header`      | bool            | `false` | Don't treat first row as headers  |
| `--no-infer`       | bool            | `false` | Return all values as strings      |

## Project structure

```text
nu_plugin_xlsx/
├── Cargo.toml
├── AGENTS.md                     # Working conventions: git workflow, release mechanics
├── LICENSE
├── README.md
├── SPEC.md
├── .github/workflows/
│   ├── ci.yml                    # fmt, clippy, test on every push
│   └── release.yml               # Tagged builds and GitHub release
├── scripts/
│   └── check-nu-metadata.sh      # Guards the +nu- claim against Cargo.lock
└── src/
    ├── main.rs                   # Entry point: serve_plugin()
    ├── lib.rs                    # Plugin struct, registers commands
    └── to_xlsx.rs                # `to xlsx` command + inline tests
```

## Build & install

```bash
cargo build --release
plugin add target/release/nu_plugin_xlsx
plugin use xlsx
```

Both commands are needed, and they do different things. `plugin add` records the
binary's signatures in the registry file (`$nu.plugin-path`) and explicitly
*does not* bring the commands into scope. `plugin use` is the parser keyword
that loads them from the registry into scope — and it loads them for the
current session only, so it belongs in the autoload config for the commands to
survive a restart. Registering at install time is not enough.

Installing from crates.io requires a Nushell matching the release's `+nu-`
metadata; see [Nushell version compatibility](#nushell-version-compatibility).

## Design principles

1. **Idiomatic Nushell.** Follow the conventions of `to csv`, `to json`, `from xlsx`. Emit binary, accept pipeline input, use standard flags.
2. **Correct by default.** Type mapping should just work without flags. A bare `ls | to xlsx | save files.xlsx` should produce a well-formatted spreadsheet.
3. **Progressive formatting.** Zero-config output is good. Flags unlock better output. A future config-record system unlocks full `rust_xlsxwriter` power.
4. **Symmetry.** `from xlsx` and `to xlsx` should be inverses: `data | to xlsx | from xlsx` should round-trip cleanly. For a datetime that means its wall-clock time, not its instant: see the type mapping.

## Implementation notes

- **Plugin trait**: `PluginCommand` with `PipelineData` — collects input via `into_value()`.
- **Binary output**: `Value::binary(bytes, span)`.
- **Binary passthrough, declared**: the input types are table, record — and binary, which comes back unchanged. The third exists for one caller: `save foo.xlsx` converts a binary value by its file extension, so `to xlsx --raw | save foo.xlsx` — the only way to pass a flag when saving — reaches `run` a second time with the bytes the first call produced, and so do bytes stored in a variable and saved later. Until Nushell 0.116 `save` called the converter directly, bypassing the parser's input-type check, and an undeclared passthrough was enough; from 0.117 `save` evaluates it through the engine — `convert_to_extension` in `nu-command`'s `save.rs` builds an `ir::Call` and hands it to `eval_ir_call`, whose `check_input_types` (in `nu-engine`'s `eval_ir.rs`) raises `OnlySupportsThisInputType` before `run` is reached; both read in the 0.117.0 sources. Hence the declaration. Only bytes starting with a zip local-file-header signature pass through (an xlsx is a zip with entries; an empty archive is not accepted); other bytes are refused with a pointer to `save --raw`, since the only way they arrive is a `.xlsx` name on data that is not one. The passthrough was removed once, on 2026-09-06, on the premise that the parser never lets binary through and that `save` writes binary as it is; 0.3.0 and 0.3.1 shipped with the explicit form broken on every minor. The smoke runs the declared examples, which include that form, on every supported minor — so removing either the branch or the declaration turns CI red.
- **Input/output types**: Two variants — `Type::table()` (sugar) and `Type::record()` (multi-sheet). Both produce `Type::Binary`. Use the helpers, never the raw enum variants: the helpers are the API's stability surface across Nushell minors.
- **Error handling**: `LabeledError` with `Span` from the source value.
- **Lints**: `clippy::pedantic`, deny `unsafe_code` and `unwrap_used`.
- **Edition**: Rust 2021 (matches `nu-plugin`).

## Open questions

- [ ] Which `rust_xlsxwriter` Table style to use as default?
- [ ] Should releases cover Windows on ARM? Five targets ship as of 0.3.0:
      Linux on x86 and ARM (static musl, so any distribution), macOS on both
      architectures, and Windows on x86. Of what remains, Nushell's own
      0.115.1 downloads put Windows ARM at 153, level with the Intel macOS
      build already shipped, while armv7, RISC-V and LoongArch draw under 200
      between them. The question is whether a target can be added without
      giving up the rule that every archive is installed and loaded on its own
      architecture before it is published.
