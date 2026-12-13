#!/usr/bin/env bash
# S13: task dispatch, config defaults and argument forwarding without a terminal.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/lode-project-runner.XXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir "$work/project"
cp "$root/run.sh" "$work/project/"
runner="$work/project/run.sh"
cd "$work"
export NO_COLOR=1

cat >project/run.toml <<'TOML'
[build]
default = "working-directory"
working-directory = 'pwd' # Check the working directory.
fail = 'exit 7' # Return the task exit status.

[test]
unavailable = "No automated tests."

[examples]
echo = 'touch example-ran && printf "%s\n"' # Print argument values.
TOML

"$runner" </dev/null >stdout
grep -q 'Usage: ./run.sh' stdout
grep -q 'working-directory (default: run.toml)' stdout
grep -q 'Check the working directory.' stdout
"$runner" examples --help </dev/null >stdout
grep -q 'Print argument values.' stdout
[[ $(cat stdout) != *working-directory* ]]

argument='a space; $(touch unexpected)'
"$runner" --dry-run examples echo -- "$argument" </dev/null >stdout
grep -Fq 'touch example-ran && printf' stdout
[[ ! -e project/example-ran ]]
"$runner" examples echo -- "$argument" '' </dev/null >stdout 2>stderr
cmp stdout <(printf '%s\n\n' "$argument")
[[ -f project/example-ran && ! -e project/unexpected ]]
grep -Fq 'touch example-ran && printf' stderr

"$runner" build </dev/null >stdout 2>stderr
cmp stdout <(cd project && pwd -P)
status=0
"$runner" build fail </dev/null >stdout 2>stderr || status=$?
[[ $status == 7 ]]

expect_error() {
  local message=$1 status=0
  shift
  "$runner" "$@" </dev/null >stdout 2>stderr || status=$?
  [[ $status == 2 && ! -s stdout ]]
  grep -Fq "$message" stderr
}
expect_error 'No automated tests.' test
expect_error 'Specify a target' examples
expect_error 'Unknown build target' build nope
printf '\necho = %s\n' "'pwd'" >>project/run.toml
expect_error 'repeated examples/echo' --help
printf 'ok - project runner defaults, preview, dispatch and error reporting\n'
