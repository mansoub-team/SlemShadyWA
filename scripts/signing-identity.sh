#!/bin/bash
# The self-signed certificate that signs every release. macOS ties Full Disk Access and the other
# permissions to it, so the same one must sign every version. Keep a backup: a new certificate
# means every user grants the permissions again.
#
#   signing-identity.sh                   create it once, then print its SHA-1 and name
#   signing-identity.sh find              print them, or fail when there is none
#   signing-identity.sh export <file>     write an encrypted backup (.p12)
#   signing-identity.sh import <file>     restore a backup, for example on a new Mac
#   signing-identity.sh codesign <args>   run codesign with the identity
#   signing-identity.sh unlock            unlock for one build, which then sets ASKCHATS_KEYCHAIN_UNLOCKED=1
#   signing-identity.sh lock              lock the keychain again
#
# Reading the keychain's password asks you to allow it: click Allow, not Always Allow.
#
# For tests, ASKCHATS_SIGNING_DIR keeps the keychain and its password in that folder, so nothing
# touches the real ones. ASKCHATS_BACKUP_PASSPHRASE answers the passphrase prompt.
set -euo pipefail

NAME="AskChats Self-Signed"
SERVICE="AskChats signing keychain"
OPENSSL=/usr/bin/openssl
if [[ -n "${ASKCHATS_SIGNING_DIR:-}" ]]; then
  KEYCHAIN="$ASKCHATS_SIGNING_DIR/signing.keychain-db"
  PASSWORD_FILE="$ASKCHATS_SIGNING_DIR/password"
else
  KEYCHAIN="$HOME/Library/Keychains/askchats-signing.keychain-db"
  PASSWORD_FILE=""
fi

fail() { echo "signing-identity: $*" >&2; exit 1; }

# Commands that carry a password go through stdin, so it never appears in the process list.
quietly() { security -i >/dev/null 2>&1; }

keychain_password() {
  if [[ -n "$PASSWORD_FILE" ]]; then
    [[ -f "$PASSWORD_FILE" ]] && cat "$PASSWORD_FILE"
  else
    security find-generic-password -a "$(id -un)" -s "$SERVICE" -w 2>/dev/null
  fi
}

store_password() {
  if [[ -n "$PASSWORD_FILE" ]]; then
    printf '%s' "$1" >"$PASSWORD_FILE"
  else
    # An updated item keeps its old access list, so it is made anew. No program is trusted to read it (-T ""),
    # so that nothing running as this user can sign as the app without the user's yes.
    security delete-generic-password -a "$(id -un)" -s "$SERVICE" >/dev/null 2>&1 || true
    printf 'add-generic-password -a "%s" -s "%s" -T "" -w "%s"\n' "$(id -un)" "$SERVICE" "$1" | quietly
  fi
}

# Without reading it, which would ask the user.
has_password() {
  if [[ -n "$PASSWORD_FILE" ]]; then
    [[ -f "$PASSWORD_FILE" ]]
  else
    security find-generic-password -a "$(id -un)" -s "$SERVICE" >/dev/null 2>&1
  fi
}

identity_sha1() {
  security find-certificate -c "$NAME" -Z "$KEYCHAIN" 2>/dev/null | awk '/SHA-1 hash:/ { print $NF; exit }'
}

find_identity() {
  [[ -f "$KEYCHAIN" ]] || return 1
  has_password || return 1
  local sha
  sha="$(identity_sha1)"
  [[ -n "$sha" ]] || return 1
  # A certificate without its private key cannot sign.
  security find-identity -p codesigning "$KEYCHAIN" | grep -q "$sha" || return 1
  echo "$sha $NAME"
}

search_list() {
  LIST=()
  local line
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line#\"}"
    line="${line%\"}"
    [[ -n "$line" ]] && LIST+=("$line")
  done < <(security list-keychains -d user)
}

unlock() {
  local password
  if ! password="$(keychain_password)"; then
    has_password || fail "the keychain password is missing. Restore a backup with: $0 import <file>"
    fail "macOS asked to read the signing password and got no yes. Run this again and click Allow."
  fi
  printf 'unlock-keychain -p "%s" "%s"\n' "$password" "$KEYCHAIN" | quietly || fail "could not unlock $KEYCHAIN"
}

lock() {
  [[ ! -f "$KEYCHAIN" ]] || security lock-keychain "$KEYCHAIN"
}

after_signing() {
  security list-keychains -d user -s ${ORIGINAL[@]+"${ORIGINAL[@]}"}
  [[ -n "${ASKCHATS_KEYCHAIN_UNLOCKED:-}" ]] || lock
}

# codesign only finds identities in the search list, so the keychain joins it for one command.
# The list is put back exactly as it was, also when the command fails.
run_codesign() {
  find_identity >/dev/null || fail "there is no signing identity yet. Run $0 first."
  # A build unlocks once for all its signatures, and locks when it ends.
  [[ -n "${ASKCHATS_KEYCHAIN_UNLOCKED:-}" ]] || unlock
  local sha
  sha="$(identity_sha1)"
  search_list
  ORIGINAL=(${LIST[@]+"${LIST[@]}"})
  trap after_signing EXIT
  trap 'exit 130' INT TERM
  security list-keychains -d user -s ${ORIGINAL[@]+"${ORIGINAL[@]}"} "$KEYCHAIN"
  codesign --sign "$sha" --keychain "$KEYCHAIN" "$@"
}

work_folder() {
  umask 077
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
}

# Puts the identity of a .p12 into a new keychain. A half-made keychain is removed again.
install_identity() {
  local p12="$1" p12_password="$2" password
  password="$($OPENSSL rand -hex 32)"
  printf 'create-keychain -p "%s" "%s"\n' "$password" "$KEYCHAIN" | quietly || fail "could not create $KEYCHAIN"
  trap 'security delete-keychain "$KEYCHAIN" >/dev/null 2>&1; rm -rf "$WORK"' EXIT
  # No time limit and no lock on sleep: a long build must not end in a password prompt.
  security set-keychain-settings "$KEYCHAIN"
  printf 'unlock-keychain -p "%s" "%s"\n' "$password" "$KEYCHAIN" | quietly || fail "could not unlock the new keychain"
  printf 'import "%s" -k "%s" -f pkcs12 -P "%s" -T /usr/bin/codesign -T /usr/bin/security\n' \
    "$p12" "$KEYCHAIN" "$p12_password" | quietly || fail "could not import the certificate"
  printf 'set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "%s" "%s"\n' "$password" "$KEYCHAIN" |
    quietly || fail "could not allow codesign to use the key"
  store_password "$password" || fail "could not save the keychain password"
  find_identity >/dev/null || fail "the identity is not usable"
  trap 'rm -rf "$WORK"' EXIT
}

create() {
  if [[ -f "$KEYCHAIN" ]]; then
    find_identity || fail "$KEYCHAIN exists but cannot be used. Move it away, then restore a backup with: $0 import <file>"
    return
  fi
  work_folder
  cat >"$WORK/certificate.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = $NAME
[use]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
  # 7305 days are twenty years.
  $OPENSSL req -x509 -newkey rsa:3072 -sha256 -nodes -days 7305 -config "$WORK/certificate.conf" \
    -keyout "$WORK/key.pem" -out "$WORK/certificate.pem" 2>/dev/null || fail "could not make the certificate"
  local passphrase
  passphrase="$($OPENSSL rand -hex 24)"
  PASS="$passphrase" $OPENSSL pkcs12 -export -name "$NAME" -inkey "$WORK/key.pem" -in "$WORK/certificate.pem" \
    -out "$WORK/identity.p12" -passout env:PASS
  mkdir -p "$(dirname "$KEYCHAIN")"
  install_identity "$WORK/identity.p12" "$passphrase"
  # A release made right after creating the identity needs no password prompt.
  [[ -n "${ASKCHATS_KEYCHAIN_UNLOCKED:-}" ]] || lock
  find_identity
}

# Reads a passphrase into PASSPHRASE. "new" asks twice and wants a long one.
ask_passphrase() {
  if [[ -n "${ASKCHATS_BACKUP_PASSPHRASE:-}" ]]; then
    PASSPHRASE="$ASKCHATS_BACKUP_PASSPHRASE"
  else
    [[ -t 0 ]] || fail "run this in Terminal, so the passphrase can be typed"
    read -r -s -p "Backup passphrase: " PASSPHRASE && echo >&2
    if [[ "${1:-}" == new ]]; then
      local again
      read -r -s -p "Again: " again && echo >&2
      [[ "$PASSPHRASE" == "$again" ]] || fail "the two passphrases differ"
    fi
  fi
  if [[ "${1:-}" == new && ${#PASSPHRASE} -lt 12 ]]; then
    fail "use a passphrase of at least 12 characters"
  fi
}

# Rewrites a .p12 under another passphrase. The private key only passes through pipes.
rewrap() {
  local input="$1" from="$2" output="$3" to="$4" pem
  shift 4
  pem="$(PASS="$from" $OPENSSL pkcs12 -in "$input" -passin env:PASS -nodes 2>/dev/null)" ||
    fail "wrong passphrase, or not a backup file"
  PASS="$to" $OPENSSL pkcs12 -export -name "$NAME" "$@" -passout env:PASS -out "$output" \
    -inkey <(printf '%s\n' "$pem") -in <(printf '%s\n' "$pem")
}

export_backup() {
  local output="${1:-}"
  [[ -n "$output" ]] || fail "say where to write the backup: $0 export <file>"
  [[ ! -e "$output" ]] || fail "$output exists already"
  find_identity >/dev/null || fail "there is no signing identity to back up. Run $0 first."
  ask_passphrase new
  work_folder
  local temporary
  temporary="$($OPENSSL rand -hex 24)"
  unlock
  trap 'lock; rm -rf "$WORK"' EXIT
  printf 'export -k "%s" -t identities -f pkcs12 -P "%s" -o "%s"\n' "$KEYCHAIN" "$temporary" "$WORK/identity.p12" |
    quietly || fail "could not read the identity from its keychain"
  rewrap "$WORK/identity.p12" "$temporary" "$output" "$PASSPHRASE" \
    -keypbe AES-256-CBC -certpbe AES-256-CBC -macalg sha256
  echo "Backed up to $output. Keep it and its passphrase somewhere safe, not in this folder."
}

import_backup() {
  local input="${1:-}"
  [[ -f "$input" ]] || fail "say which backup to restore: $0 import <file>"
  [[ ! -e "$KEYCHAIN" ]] || fail "$KEYCHAIN exists already. Move it away first."
  ask_passphrase
  work_folder
  local temporary
  temporary="$($OPENSSL rand -hex 24)"
  # macOS reads the classic format most reliably, so the backup is rewrapped before the import.
  rewrap "$input" "$PASSPHRASE" "$WORK/identity.p12" "$temporary"
  mkdir -p "$(dirname "$KEYCHAIN")"
  install_identity "$WORK/identity.p12" "$temporary"
  lock
  find_identity
}

case "${1:-create}" in
  create) create ;;
  find) find_identity ;;
  export) export_backup "${2:-}" ;;
  import) import_backup "${2:-}" ;;
  codesign) shift; run_codesign "$@" ;;
  unlock) [[ -z "${ASKCHATS_KEYCHAIN_UNLOCKED:-}" ]] || exit 0
          find_identity >/dev/null || fail "there is no signing identity yet. Run $0 first."; unlock ;;
  lock) lock ;;
  *) fail "unknown command: $1" ;;
esac
