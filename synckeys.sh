#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || -z "${1:-}" ]]; then
    echo "Usage: $0 <github_username>" >&2
    exit 1
fi

GITHUB_USER="$1"
KEY_URL="https://raw.githubusercontent.com/${GITHUB_USER}/<repo>/main/authorized_keys"
AUTH_FILE="$HOME/.ssh/authorized_keys"
TMP_FILE=$(mktemp)

# Ensure temp file is always cleaned up on exit
trap 'rm -f "$TMP_FILE"' EXIT

curl -fsSL "$KEY_URL" -o "$TMP_FILE"

# Verify the downloaded file contains valid SSH public keys before replacing
if ssh-keygen -lf "$TMP_FILE" >/dev/null 2>&1; then
    mkdir -p "$(dirname "$AUTH_FILE")"
    chmod 700 "$(dirname "$AUTH_FILE")"
    chmod 600 "$TMP_FILE"
    mv "$TMP_FILE" "$AUTH_FILE"
    echo "Updated $AUTH_FILE from $GITHUB_USER"
else
    echo "Error: Downloaded file failed SSH key validation." >&2
    exit 1
fi
