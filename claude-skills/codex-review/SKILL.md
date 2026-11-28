---
name: codex-review
description: Get an independent critical review from OpenAI Codex (a different model family) of the current code changes or of a design doc or plan, then fix and re-review until no material issues remain.
disable-model-invocation: true
argument-hint: "[--uncommitted | --base <branch> | --commit <sha> | <doc-path>...]"
---

# Codex review

Codex gives a second opinion from a different model family. Its findings are claims to check, not orders. Codex only reviews: you decide what changes, so every prompt to Codex says not to modify files.

Run every `codex` command with the Bash tool, a 600000 ms timeout, and `</dev/null` (Codex otherwise waits on stdin). Do not pass sandbox or approval flags; those come from `~/.codex/config.toml`. If Codex says it is not logged in, ask the user to run `codex login`.

## Start a review

**Code.** No argument means `--base main`. Also accepted: `--uncommitted`, `--commit <sha>`. Do not add a prompt: Codex rejects a prompt together with these flags. `--base` sees only committed changes: if `git status` shows uncommitted or untracked files, commit them first or also run an `--uncommitted` review.

    d=$(mktemp -d)
    codex exec review --base main --json -o "$d/review.md" </dev/null >"$d/events.jsonl"

**Design doc or plan.** Pass the file paths in the prompt.

    d=$(mktemp -d)
    codex exec --skip-git-repo-check --json -o "$d/review.md" "Adversarial design review of: <paths>. Review only: do not create, modify or delete any files. Read them and the code they affect. Challenge assumptions. Find gaps, contradictions, and security, scaling, integration and testability risks. One finding per issue: ID, severity, location, issue, suggested fix. End with APPROVED or CHANGES_REQUESTED." </dev/null >"$d/events.jsonl"

Session id, for follow-ups:

    jq -r 'select(.type=="thread.started").thread_id' "$d/events.jsonl"

## Loop

1. Read `$d/review.md`. Check each finding against the real code or doc.
2. Run `git status`. If Codex changed files anyway, show the user the changes and keep none of them unreviewed.
3. Real: fix it. Wrong: note why. A tradeoff or a large design change: ask the user.
4. To question a finding or push back: `codex exec resume --skip-git-repo-check -o "$d/reply.md" <session-id> "<message> (Review only: do not modify files.)" </dev/null`
5. After fixes, run the tests and linters, then review again.
   - Code: run the same `codex exec review` command again. For `--commit <sha>`, review the fixes instead: `--uncommitted`, or `--base <sha>` once they are committed. The original commit never changes.
   - Design: `codex exec resume --skip-git-repo-check -o "$d/review.md" <session-id> "I changed: <summary>. Review again. Review only: do not modify files." </dev/null`
6. Stop when no material findings remain, or after 3 rounds. After 3 rounds, ask the user how to continue.

Report the number of rounds, findings fixed, findings rejected (with the reason), and items left for the user.
