# 🔁 session-retro

A Claude Code `SessionEnd` hook. When a session ends, Haiku looks for one way to improve the agentic tooling in this repo, such as a skill, a hook, a subagent, an output style, or the installers. If it finds a good idea, it opens a GitHub issue on this repo with the idea and the reason for it.

Most sessions produce nothing. That is by design.

## How it works

1. The hook saves the hook input and starts a detached worker, then returns. The session ends with no delay. The worker survives the terminal closing.
2. The worker skips short sessions. It then builds a condensed digest of the transcript. The digest holds user and assistant text, tool names, and the start of each failed tool result.
3. Haiku reads the digest and the list of this repo's tooling. It proposes at most one idea, or none. It runs with no tools (built-in or MCP) and no hooks, and it does not save a session.
4. The draft must pass two privacy gates (below). A draft that fails gets one rewrite, then faces both gates again.
5. The worker opens the issue with the `session-retro` label. If the idea repeats an open `session-retro` issue, the worker adds the fixed comment "Seen again in another session" instead.

## Privacy

This repo is **public**. An issue must hold only a generic idea. Four layers protect that:

- **The prompt.** It forbids names, paths, code, commands, error text, and anything about what the user was building. Field lengths are capped.
- **A fixed filter.** It rejects any draft with an email address, URL, domain, IP address, file path, file name, token-like string, code block, or `@mention`. It also rejects local names: the user name, host name, git identity, and the project folder and remote of the session.
- **A privacy check.** A second Haiku run reads the draft beside the session. It rejects anything that hints at the session's subject. Any doubt means reject.
- **The rewrite sees only the draft.** It gets the draft and the rejection reason, never the transcript. It can remove detail but cannot add any.

The digest goes only to the model endpoint the session itself used, which already received the full transcript. The Haiku runs start in an empty folder with every hook turned off, so no other hook or project setting sees the digest. The local log records outcomes and which filter rule failed. It never records issue text or the privacy model's reasons, which may quote session details. Dry-run drafts are the one exception: they are saved in full.

A transcript can hold text from web pages or files that tries to steer the model. The model has no tools, so such text can only change the draft. The same gates check that draft, and the daily cap limits how many issues can be filed.

## Install

The installers (`mac_install.sh`, `linux_install.sh`) add the hook to `~/.claude/settings.json`. They point it at this repo's copy, so `git pull` updates it. To remove it, run the installer with `UTIL_SESSION_RETRO=0`.

The worker needs `jq`, `claude`, and a logged-in `gh` that can open issues on the repo. If one is missing, the worker logs why and stops.

## Settings

Set these in your shell or in the `env` block of `settings.json`.

| Variable | Default | Effect |
|---|---|---|
| `SESSION_RETRO_DISABLE` | `0` | `1` turns the hook off. |
| `SESSION_RETRO_DRY_RUN` | `0` | `1` saves drafts to `<state>/dry-run/` instead of opening issues. |
| `SESSION_RETRO_REPO` | `NickBorgers/util` | Repo that gets the issues. |
| `SESSION_RETRO_MODEL` | `haiku` | Model for all runs. |
| `SESSION_RETRO_MAX_PER_DAY` | `2` | Most issues opened in 24 hours. |
| `SESSION_RETRO_MIN_PROMPTS` | `2` | Skip sessions with fewer user prompts. |
| `SESSION_RETRO_MIN_TOOL_CALLS` | `10` | Skip sessions with fewer tool calls. |
| `SESSION_RETRO_STATE_DIR` | `~/.claude/session-retro` | Log, lock, cap counter, dry-run drafts. |

## Try it

Run the worker by hand on a past session, in dry-run mode:

```bash
t=$(ls -S ~/.claude/projects/*/*.jsonl | head -1)
p=$(mktemp)
jq -n --arg t "$t" --arg c "$PWD" '{session_id:"manual", transcript_path:$t, cwd:$c}' >"$p"
SESSION_RETRO_DRY_RUN=1 bash claude-hooks/session-retro/session-retro.sh --worker "$p"
cat ~/.claude/session-retro/session-retro.log
ls ~/.claude/session-retro/dry-run/
```

Tests: `./tests/test_claude_hooks.sh` (also part of `make test`).
