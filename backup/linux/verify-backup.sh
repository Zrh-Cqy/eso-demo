#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../common/common.sh"

BACKUP_ID=""
SCOPE="DATABASE_FILES"
OUTPUT_DIR=""
STORAGE_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id) BACKUP_ID="$2"; shift 2 ;;
    --scope) SCOPE="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --storage-path) STORAGE_PATH="$2"; shift 2 ;;
    *) echo "unsupported argument: $1" >&2; exit 2 ;;
  esac
done

run() {
  require_value "${BACKUP_ID}" "--backup-id is required" >/dev/null
  require_value "${STORAGE_PATH}" "--storage-path is required" >/dev/null
  [[ -d "${STORAGE_PATH}" ]] || { echo "backup storage directory does not exist" >&2; return 1; }
  ensure_directory "${OUTPUT_DIR}"

  local manifest_tmp="${STORAGE_PATH}/manifest.json.tmp"
  local manifest="${STORAGE_PATH}/manifest.json"
  local first=true
  local total=0
  {
    printf '{"backup_id":"%s","files":[' "$(json_escape "${BACKUP_ID}")"
    while IFS= read -r -d '' artifact; do
      local relative size checksum
      relative="${artifact#"${STORAGE_PATH}/"}"
      size="$(file_size "${artifact}")"
      checksum="$(file_checksum "${artifact}")"
      if [[ "${first}" == false ]]; then printf ','; fi
      printf '{"path":"%s","size_bytes":%s,"sha256":"%s"}' \
        "$(json_escape "${relative}")" "${size}" "${checksum}"
      first=false
      total=$((total + size))
    done < <(find "${STORAGE_PATH}" -type f \( -name '*.dump' -o -name '*.dump.enc' -o -name '*.tar.gz' -o -name '*.tar.gz.enc' \) -print0)
    printf ']}\n'
  } > "${manifest_tmp}"
  mv -f -- "${manifest_tmp}" "${manifest}"
  [[ "${first}" == false ]] || { echo "no backup artifact found" >&2; return 1; }
  local checksum
  checksum="$(file_checksum "${manifest}")"
  write_result true "${OUTPUT_DIR}" "${STORAGE_PATH}" "${total}" "${checksum}" "" ""
}

# 在非条件子 shell 中启用 errexit，避免 if run 导致内部失败被忽略。
set +e
(
  set -Eeuo pipefail
  run
)
run_status=$?
set -e
if [[ ${run_status} -eq 0 ]]; then
  exit 0
else
  write_result false "${OUTPUT_DIR:-.}" "${STORAGE_PATH:-}" 0 "" "BACKUP_VERIFY_FAILED" "backup verification failed"
  exit 1
fi
