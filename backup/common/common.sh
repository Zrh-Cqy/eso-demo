#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_VERSION="backup-script-1.0.0"

require_value() {
  local value="${1:-}"
  local message="${2:-required value is missing}"
  if [[ -z "${value}" ]]; then
    echo "${message}" >&2
    return 1
  fi
  printf '%s' "${value}"
}

ensure_directory() {
  local directory
  directory="$(require_value "${1:-}" "output directory is required")"
  mkdir -p -- "${directory}"
}

json_escape() {
  local value="${1:-}"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\n'/\\n}"
  printf '%s' "${value}"
}

write_result() {
  local success="$1"
  local output_dir="$2"
  local storage_path="${3:-}"
  local size_bytes="${4:-0}"
  local checksum="${5:-}"
  local error_code="${6:-}"
  local error_message="${7:-}"

  ensure_directory "${output_dir}"
  local storage_json="null"
  local checksum_json="null"
  local error_code_json="null"
  local error_message_json="null"
  if [[ -n "${storage_path}" ]]; then storage_json="\"$(json_escape "${storage_path}")\""; fi
  if [[ -n "${checksum}" ]]; then checksum_json="\"$(json_escape "${checksum}")\""; fi
  if [[ -n "${error_code}" ]]; then error_code_json="\"$(json_escape "${error_code}")\""; fi
  if [[ -n "${error_message}" ]]; then error_message_json="\"$(json_escape "${error_message}")\""; fi

  printf '{"success":%s,"storage_path":%s,"size_bytes":%s,"checksum":%s,"script_version":"%s","error_code":%s,"error_message":%s}\n' \
    "${success}" "${storage_json}" "${size_bytes}" "${checksum_json}" "${SCRIPT_VERSION}" \
    "${error_code_json}" "${error_message_json}" > "${output_dir}/result.json"
}

file_size() {
  stat -c '%s' -- "$1"
}

file_checksum() {
  sha256sum -- "$1" | awk '{print $1}'
}

protect_artifact() {
  local artifact_path="$1"
  if [[ "${EJOB_BACKUP_ENCRYPTION_ENABLED:-false}" != "true" ]]; then
    printf '%s' "${artifact_path}"
    return 0
  fi
  local openssl_path="${EJOB_BACKUP_OPENSSL_PATH:-openssl}"
  local key_file
  key_file="$(require_value "${EJOB_BACKUP_ENCRYPTION_KEY_FILE:-}" "EJOB_BACKUP_ENCRYPTION_KEY_FILE is not configured")" || return 1
  [[ -f "${key_file}" ]] || { echo "encryption key file does not exist" >&2; return 1; }
  local encrypted_path="${artifact_path}.enc"
  if ! "${openssl_path}" enc -aes-256-cbc -pbkdf2 -salt -in "${artifact_path}" -out "${encrypted_path}" -pass "file:${key_file}"; then
    cleanup_file "${encrypted_path}"
    return 1
  fi
  rm -f -- "${artifact_path}" || return 1
  printf '%s' "${encrypted_path}"
}

unprotect_artifact() {
  local artifact_path="$1"
  if [[ "${artifact_path}" != *.enc ]]; then
    printf '%s' "${artifact_path}"
    return 0
  fi
  local openssl_path="${EJOB_BACKUP_OPENSSL_PATH:-openssl}"
  local key_file
  key_file="$(require_value "${EJOB_BACKUP_ENCRYPTION_KEY_FILE:-}" "EJOB_BACKUP_ENCRYPTION_KEY_FILE is not configured")" || return 1
  [[ -f "${key_file}" ]] || { echo "encryption key file does not exist" >&2; return 1; }
  local plain_path
  plain_path="$(mktemp "$(temp_root)/ejob-restore-XXXXXX")" || return 1
  if ! "${openssl_path}" enc -d -aes-256-cbc -pbkdf2 -in "${artifact_path}" -out "${plain_path}" -pass "file:${key_file}"; then
    cleanup_file "${plain_path}"
    return 1
  fi
  printf '%s' "${plain_path}"
}

temp_root() {
  local root="${EJOB_BACKUP_TEMP_ROOT:-${TMPDIR:-/tmp}}"
  mkdir -p -- "${root}"
  printf '%s' "${root}"
}

cleanup_file() {
  local path="${1:-}"
  if [[ -n "${path}" && -f "${path}" ]]; then rm -f -- "${path}"; fi
}
