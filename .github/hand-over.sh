#!/bin/bash
# Puts what a job of ios-check.yml found (its log, its pictures) on a branch of its own, one commit that replaces the last one.
set -euo pipefail
cd "$RUNNER_TEMP/results"
for log in *.log; do
  [ -f "$log" ] || continue
  grep -nE "error:|✘|recorded an issue|Fatal error|failed after|\*\* .* \*\*" "$log" | sort -u -t: -k2 | head -400 > "${log%.log}.errors.txt" || true
  if [ "$(wc -c < "$log")" -gt 20000000 ]; then tail -c 20000000 "$log" > "$log.end" && mv "$log.end" "$log"; fi
done
printf '%s\n%s\n' "$GITHUB_SHA" "$ENDED" > state.txt
git init -q .
git checkout -q -b results
git add -A
git -c user.name="iPhone check" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" commit -q -m "$WHAT $ENDED ${GITHUB_SHA:0:8}"
git push -q -f "https://x-access-token:${TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "HEAD:refs/heads/ios-desk-results-${WHAT}"
