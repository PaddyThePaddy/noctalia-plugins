#!/bin/sh
# Idle Indicator - describe every swayidle running for this user.
#
# For each process prints:
#   pid <pid>
#   cwd <working directory>           (to resolve a relative -C path)
#   env HOME=... / env XDG_CONFIG_HOME=...   (where swayidle looks for its config)
#   arg <argument>                    (one per argv element, \ and newline escaped)
# lib/swayidle.luau (decodeProcs) reads this. Prints nothing if none runs.

for pid in $(pgrep -u "$(id -u)" -x swayidle 2>/dev/null); do
  [ -r "/proc/$pid/cmdline" ] || continue
  printf 'pid %s\n' "$pid"
  printf 'cwd %s\n' "$(readlink "/proc/$pid/cwd" 2>/dev/null)"
  tr '\0' '\n' 2>/dev/null <"/proc/$pid/environ" | grep -E '^(HOME|XDG_CONFIG_HOME)=' | sed 's/^/env /'
  sed -z -e 's/\\/\\\\/g' -e 's/\n/\\n/g' "/proc/$pid/cmdline" 2>/dev/null | tr '\0' '\n' | sed 's/^/arg /'
done
exit 0
