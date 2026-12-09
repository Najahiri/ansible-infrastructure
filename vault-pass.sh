#!/bin/sh
# Prints the Ansible Vault password.
# Where it is stored is set in .env (VAULT_PASSWORD_FILE); see .env.example.
set -eu
here="$(dirname "$0")"
[ -f "$here/.env" ] && . "$here/.env"
: "${VAULT_PASSWORD_FILE:?Set VAULT_PASSWORD_FILE in .env (see .env.example)}"
cat "$VAULT_PASSWORD_FILE"