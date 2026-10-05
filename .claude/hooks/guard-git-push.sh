#!/bin/bash
# PreToolUse guard for git push.
#
# Pushing is allowed only in cloud sessions (claude.ai/code, including the
# phone app), where Claude Code sets CLAUDE_CODE_REMOTE=true, and only from a
# branch other than main/master, without naming main/master and without force.
# Everywhere else, including the local CLI and Remote Control sessions that run
# on this machine, every push is blocked.
#
# Only exit code 2 blocks a tool call; any other failure lets it through. So a
# failed parse must not end the script early: it falls back to a plain
# substring check, which blocks rather than allows.

IFS= read -r -d '' input
command_matches() {
    jq -r --arg re "$1" '(.tool_input.command // "") | test($re)' <<<"$input" 2>/dev/null
}

is_push=$(command_matches '\bgit\b[\s\S]*\bpush\b')
if [ "$is_push" != true ] && [ "$is_push" != false ]; then
    [[ $input == *git*push* ]] && is_push=true || is_push=false
fi
[ "$is_push" = true ] || exit 0

cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)
branch=$(git -C "${cwd:-$PWD}" branch --show-current 2>/dev/null)
risky=$(command_matches 'main|master|--force|--mirror|(^|\s)-[A-Za-z]*f|(^|\s)\+')

if [ "$CLAUDE_CODE_REMOTE" = true ] && [ -n "$branch" ] \
    && [ "$branch" != main ] && [ "$branch" != master ] && [ "$risky" = false ]; then
    exit 0
fi

echo "git push blocked: only allowed in cloud sessions, from a feature branch, without force or main/master." >&2
exit 2
