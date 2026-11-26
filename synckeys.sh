#!/usr/bin/env bash
set -euo pipefail

KEY_URL="https://raw.githubusercontent.com/<user>/<repo>/main/authorized_keys"
AUTH_FILE="$HOME/.ssh/authorized_keys"
TMP_FILE=$(mktemp)

curl -fsSL "$KEY_URL" -o "$TMP_FILE"

# Verify the downloaded file contains valid SSH public keys before replacing
if ssh-keygen -lf "$TMP_FILE" >/dev/null 2>&1; then
    chmod 600 "$TMP_FILE"
    mv "$TMP_FILE" "$AUTH_FILE"
else
    rm -f "$TMP_FILE"
    echo "Error: Downloaded file failed SSH key validation." >&2
    exit 1
fi
