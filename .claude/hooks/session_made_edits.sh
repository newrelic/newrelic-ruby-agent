#!/usr/bin/env bash
# Exits 0 if the current Claude session has edited files, 1 otherwise. Reads the Stop hook's
# JSON input on stdin. Bash edits are detected heuristically, so unknown cases count as edits.
set -uo pipefail

TRANSCRIPT="$(jq -r '.transcript_path // empty' 2>/dev/null)"
if [ -z "$TRANSCRIPT" ] || [ ! -f "$TRANSCRIPT" ]; then
  exit 0
fi

jq -e -s '
  [ .[] | .message?.content? | arrays | .[]
    | select(.type? == "tool_use")
    | select(
        (.name | IN("Edit", "Write", "MultiEdit", "NotebookEdit"))
        or (.name == "Bash" and ((.input.command // "")
              | test("sed -i|perl -i|rubocop [^|]*-[aA]\\b|>>? *[^&/ ]|\\btee\\b|\\b(mv|cp|rm|touch|patch)\\b|git (apply|checkout|restore|stash)")))
      )
  ] | length > 0
' "$TRANSCRIPT" >/dev/null 2>&1
