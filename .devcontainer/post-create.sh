#!/usr/bin/env bash
# Runs once when the container is created, before the firewall starts.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "post-create: git and GitHub"
git config --global pull.ff only
git config --global init.defaultBranch main
# origin may be an SSH remote, but the firewall only allows HTTPS to GitHub.
# Inside the container, send git@github.com: over HTTPS (with the gh sign-in once there is one).
git config --global url."https://github.com/".insteadOf "git@github.com:"

# The token is optional, so the container opens on any machine. It comes from GH_TOKEN=<token>
# in .env in the repository root, read here as data (never sourced) and stored by gh in its
# config volume. Without it, gh and git push stay signed out until you sign in.
token=""
if [ -f .env ]; then
    token=$(grep -m 1 -E '^[[:space:]]*GH_TOKEN=' .env | cut -d= -f2- | tr -d "\r\"' " || true)
fi
if [ -n "$token" ]; then
    if printf '%s\n' "$token" | gh auth login --hostname github.com --git-protocol https --with-token; then
        echo "post-create: gh signed in with the token from .env"
    else
        echo "post-create: WARNING: gh did not accept the token in .env. Check it, then rebuild." >&2
    fi
fi
unset token
if gh auth token >/dev/null 2>&1; then
    gh auth setup-git
else
    echo "post-create: gh is not signed in. The container works, but /next-task and /open-pr need GitHub."
    echo "post-create: put GH_TOKEN=<token> in .env and rebuild, or run 'gh auth login --with-token' then 'gh auth setup-git' in the container."
fi

echo "post-create: Python environment for the lab"
python3 -m venv .venv
if [ -f lab/requirements.txt ]; then
    .venv/bin/pip install --require-hashes -r lab/requirements.txt
fi

echo "post-create: PowerShell dev modules and shipped dependencies"
if [ -f build/build.ps1 ]; then
    pwsh -NoLogo -NoProfile -Command './build/build.ps1 -Task Bootstrap, Fetch'
else
    echo "post-create: build/build.ps1 does not exist yet (before P0.2), skipped"
fi

echo "post-create: checking that sudo is limited"
if sudo -n -l 2>/dev/null | grep -qE 'NOPASSWD: *ALL'; then
    echo "post-create: WARNING: the user has unrestricted sudo. Check .devcontainer/Dockerfile." >&2
    exit 1
fi

echo "post-create: checking that the harness folders are read-only"
for dir in .claude .devcontainer; do
    if touch "$dir/.mira-write-test" 2>/dev/null; then
        rm -f "$dir/.mira-write-test"
        echo "post-create: WARNING: $dir is writable in the container. Check the mounts in .devcontainer/devcontainer.json." >&2
        exit 1
    fi
done

echo "post-create: checking that the Claude Code config folder is writable"
if [ ! -w "$HOME/.claude" ]; then
    echo "post-create: WARNING: $HOME/.claude is not writable, so Claude Code cannot save the sign-in." >&2
    echo "post-create: On the host: close the container window, run 'docker volume ls' and 'docker volume rm' on the mira-claude-config-... volume, then rebuild." >&2
    exit 1
fi

echo "post-create: done"
