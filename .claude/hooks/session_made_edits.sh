#!/usr/bin/env bash
# Exits 0 if the current Claude session has edited files, 1 otherwise. Reads the Stop hook's
# JSON input on stdin. Bash edits are detected heuristically, so unknown cases count as edits.
set -uo pipefail

TRANSCRIPT="$(jq -r '.transcript_path // empty' 2>/dev/null)"
if [ -z "$TRANSCRIPT" ] || [ ! -f "$TRANSCRIPT" ]; then
  exit 0
fi

# -R + fromjson? skips lines that aren't valid JSON, such as a partly written last line.
# Agent/Task count as edits because subagent tool calls live in separate transcripts.
jq -R -n -e '
  [ inputs | fromjson? | .message?.content? | arrays | .[]
    | select(.type? == "tool_use")
    | select(
        (.name | IN("Edit", "Write", "MultiEdit", "NotebookEdit", "Agent", "Task"))
        or (.name == "Bash" and ((.input.command // "")
              | test("sed -i|perl -i|rubocop [^|]*-[aA]\\b|>>? *[^&/ ]|\\btee\\b|\\b(mv|cp|rm|touch|patch)\\b|git (apply|checkout|restore|stash)")))
      )
  ] | length > 0
' "$TRANSCRIPT" >/dev/null 2>&1
status=$?

# jq -e exits 1 only for a false result; any other failure is unknown, so count it as edits.
if [ "$status" -eq 1 ]; then
  exit 1
fi
exit 0
