# Exercise `to xlsx` inside a real Nushell, through the plugin protocol.
#
# The unit tests call the Rust function directly; nothing there proves that a
# binary loads into a given Nushell and answers on the wire. This script does.
# Run it with the plugin loaded for the session only, so a registered build
# cannot answer in place of the one under test:
#
#   nu --plugin-config <scratch> --plugins <path/to/nu_plugin_xlsx> -- scripts/smoke.nu
#
# Every case round-trips through Nushell's own `from xlsx`. Excel has no
# integer type, so numbers come back as floats: the expectations say 1.0.
use std/assert

# Single table: sugar for {Sheet1: $table}.
assert equal ([[a b]; [1 2]] | to xlsx | from xlsx) {Sheet1: [[a b]; [1.0 2.0]]}

# Record of tables: one sheet per key, in key order.
let multi = ({one: [[x]; [1]], two: [[y]; ["s"]]} | to xlsx | from xlsx)
assert equal ($multi | columns) [one two]
assert equal $multi.two.0.y "s"

# Empty table: a workbook with an empty Sheet1, not an error.
assert equal ([] | to xlsx | from xlsx) {Sheet1: []}

# Type mapping: string, float, bool survive; a date reads back as a datetime.
let row = ([[f s b d]; [1.5 "x" true 2024-01-02]] | to xlsx | from xlsx | get Sheet1.0)
assert equal $row.f 1.5
assert equal $row.s "x"
assert equal $row.b true
assert equal ($row.d | describe) "datetime"
assert equal ($row.d | format date "%Y-%m-%d") "2024-01-02"

# A datetime keeps its wall-clock time whatever its offset, and a second pass does
# not move it (#37). Compared as text: the offset that comes back is the reading
# machine's, so the instant is not expected to survive.
let clock = {|book| $book | get Sheet1.0.d | format date "%Y-%m-%d %H:%M:%S" }
let once = ([[d]; [2026-12-11T14:00:00+08:00]] | to xlsx | from xlsx)
assert equal (do $clock $once) "2026-12-11 14:00:00"
assert equal (do $clock ($once | to xlsx | from xlsx)) "2026-12-11 14:00:00"

# Wrong input is an error, not a workbook. The parser rejects a literal string
# before runtime, so it goes through an `any` to reach the plugin.
let bad: any = "not a table"
assert (try { $bad | to xlsx; false } catch { true }) "a string must be rejected"

# Bytes that are not a workbook must not pass through: a `.xlsx` name on arbitrary
# data is a mistake, and the message points at `save --raw` for the rare intent.
let bad: any = 0x[00 01 02]
assert (try { $bad | to xlsx; false } catch { true }) "non-xlsx bytes must be refused"

# The examples `to xlsx --help` shows. They are read back from Nushell rather
# than copied here, so the help text and this check cannot drift apart. Each
# runs in a fresh directory, since `save` refuses to overwrite, in a child
# Nushell loading this same plugin through a throwaway registry, so a
# registered build cannot answer in its place. An example passes when it
# succeeds and either writes an .xlsx that reads back, or returns xlsx bytes.
let plugin = (plugin list | where name == xlsx | get 0.filename)
let examples = (scope commands | where name == "to xlsx" | get 0.examples)
assert ($examples | is-not-empty) "`to xlsx` declares no examples"
for ex in $examples {
  let dir = (mktemp --directory)
  "seed" | save ($dir | path join seed.txt)
  let script = $"cd r#'($dir)'#; ($ex.example) | describe"
  let run = (^$nu.current-exe --no-config-file --plugin-config ($dir | path join plugins.msgpackz) --plugins $plugin -c $script | complete)
  assert equal $run.exit_code 0 $"example failed: ($ex.example)\n($run.stderr)"
  let written = (ls $dir | where name =~ '\.xlsx$' | get name)
  if ($written | is-empty) {
    assert ($run.stdout | str trim | str starts-with "binary") $"example wrote no file and returned no xlsx bytes: ($ex.example)"
  } else {
    for f in $written { open --raw $f | from xlsx | ignore }
  }
  rm -r -f $dir
}

print $"smoke ok · Nushell ((version).version)"
