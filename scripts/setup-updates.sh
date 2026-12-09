#!/usr/bin/env bash
# One-time setup of update signing (maintainer only).
#
# Creates the key pair, keeps the private half outside the repository and writes the
# public half to update/public-key.txt, which builds embed in the app. It uploads
# nothing: it prints the command that gives GitHub Actions the private half.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="$HOME/.config/wisp-release"
KEY="$DIR/update-key"

[[ ! -e "$ROOT/update/public-key.txt" ]] || { echo "update/public-key.txt already exists. Changing the key would strand installed copies." >&2; exit 1; }
mkdir -p "$DIR"; chmod 700 "$DIR"
swift "$ROOT/scripts/update_key.swift" new "$KEY" >"$ROOT/update/public-key.txt"

cat <<MSG

Done.
  Private key: $KEY   (back it up somewhere safe; never commit or share it)
  Public key:  update/public-key.txt   (commit this)

Last step, run it yourself so releases can be signed:
  GH_TOKEN="\$(gh auth token -u karanzykx)" gh secret set WISP_UPDATE_KEY --repo karanzykx/wisp < "$KEY"
MSG
