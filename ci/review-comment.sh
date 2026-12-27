#!/usr/bin/env bash
# Posts the answer of php-review.yml as one comment, and replaces that comment on a later run.
# Env: GH_TOKEN, REPO, PR, SHA and RESULT (the JSON of the review). DRY_RUN=1 prints the comment instead.
set -euo pipefail
mark='<!-- php-review -->'
# "@name" in the answer (@api, a customer's address) must not notify a GitHub user: a zero-width space breaks it.
body=$(jq -r --arg mark "$mark" --arg sha "${SHA:0:7}" '
    def line: gsub("\\s*\\n\\s*"; " ") | gsub("@"; "@\u200b");
    [$mark, "## Review by Claude of \($sha)", "",
     (if .findings | length == 0 then "Nothing found that would hurt in a real shop."
      else "Check a finding before you fix it: prove it with a test that fails first." end), "",
     (.findings | to_entries[] | .key as $n | .value |
        "**\($n + 1). `\(.file):\(.line)`** (\(if .certain then "certain" else "suspected" end)) \(.defect | line)\n"
        + "- Case: \(.scenario | line)\n- Fix: \(.fix | line)\n- Based on: \(.source | line)\n"),
     "<details><summary>What was checked</summary>\n\n\(.checked | gsub("@"; "@\u200b"))\n\n</details>"] | join("\n")' <<<"$RESULT")
[ -z "${DRY_RUN:-}" ] || { printf '%s\n' "$body"; exit 0; }
id=$(gh api --paginate "repos/$REPO/issues/$PR/comments" --jq ".[] | select(.body | startswith(\"$mark\")) | .id" | head -1)
if [ -n "$id" ]; then gh api -X PATCH "repos/$REPO/issues/comments/$id" -f body="$body" --silent
else gh api "repos/$REPO/issues/$PR/comments" -f body="$body" --silent; fi
