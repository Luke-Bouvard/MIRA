#!/usr/bin/env bash
# Runs once when the container is created, before the firewall starts.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "post-create: git and GitHub"
git config --global pull.ff only
git config --global init.defaultBranch main
# origin may be an SSH remote, but the firewall only allows HTTPS to GitHub.
# Inside the container, send git@github.com: over HTTPS.
git config --global url."https://github.com/".insteadOf "git@github.com:"
# git gets GitHub credentials only from gh (what 'gh auth setup-git' writes). The empty entry
# clears helpers set earlier for github.com. gh signs in on every start (post-start.sh).
git config --global --replace-all credential.https://github.com.helper ''
git config --global --add credential.https://github.com.helper '!gh auth git-credential'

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
