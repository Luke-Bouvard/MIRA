#!/usr/bin/env bash
# Runs on every container start: the firewall first, then the GitHub sign-in.
set -euo pipefail
cd "$(dirname "$0")/.."

sudo /usr/local/bin/init-firewall.sh

echo "post-start: GitHub sign-in"
# ~/.config/gh points to /dev/shm/gh (see the Dockerfile): memory only, empty after every stop.
# So every start begins signed out, and no credential is written to disk or to a Docker volume.
mkdir -p /dev/shm/gh
chmod 0700 /dev/shm/gh

# The token is optional, so the container opens on any machine. It comes from GH_TOKEN=<token>
# in .env in the repository root, read here as data (never sourced) and passed to gh on stdin.
token=""
if [ -f .env ]; then
    token=$(grep -m 1 -E '^[[:space:]]*GH_TOKEN=' .env | cut -d= -f2- | tr -d "\r\"' " || true)
fi
if [ -n "$token" ]; then
    if printf '%s\n' "$token" | gh auth login --hostname github.com --git-protocol https --with-token; then
        echo "post-start: gh signed in with the token from .env until the container stops"
    else
        echo "post-start: WARNING: gh did not accept the token in .env. Check it, then restart the container." >&2
    fi
else
    echo "post-start: no GH_TOKEN in .env, so gh and git push are signed out. Everything else works."
    echo "post-start: put GH_TOKEN=<token> in .env and restart the container, or run 'gh auth login --with-token' (lasts until the container stops)."
fi
unset token
