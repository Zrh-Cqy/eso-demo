#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../common/common.sh"

BACKUP_ID=""
SCOPE="DATABASE_FILES"
OUTPUT_DIR=""
STORAGE_PATH=""
SOURCE_DIR=""
TARGET_ENVIRONMENT=""
RESTORE_ID=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id) BACKUP_ID="$2"; shift 2 ;;
    --scope) SCOPE="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --storage-path) STORAGE_PATH="$2"; shift 2 ;;
    --source-dir) SOURCE_DIR="$2"; shift 2 ;;
    --target-environment) TARGET_ENVIRONMENT="$2"; shift 2 ;;
    --restore-id) RESTORE_ID="$2"; shift 2 ;;
    *) echo "unsupported argument: $1" >&2; exit 2 ;;
  esac
done

run() {
  require_value "${BACKUP_ID}" "--backup-id is required" >/dev/null
  require_value "${STORAGE_PATH}" "--storage-path is required" >/dev/null
  require_value "${SOURCE_DIR}" "--source-dir is required" >/dev/null
  [[ -d "${STORAGE_PATH}" ]] || { echo "backup storage directory does not exist" >&2; return 1; }
  ensure_directory "${OUTPUT_DIR}"
  mkdir -p -- "${SOURCE_DIR}"

  local artifact
  artifact="$(find "${STORAGE_PATH}" -maxdepth 1 -type f \( -name 'ejobsheet-files.tar.gz' -o -name 'ejobsheet-files.tar.gz.enc' \) -print -quit)"
  require_value "${artifact}" "file backup artifact was not found" >/dev/null
  local plain_path
  plain_path="$(unprotect_artifact "${artifact}")"
  if tar -tzf "${plain_path}" | awk '/^\// || /(^|\/)\.\.(\/|$)/ {bad=1} END {exit bad}'; then
    tar -xzf "${plain_path}" -C "${SOURCE_DIR}"
  else
    echo "file backup archive contains an unsafe path" >&2
    return 1
  fi
  local temp_dir
  temp_dir="$(temp_root)"
  if [[ "${plain_path}" == "${temp_dir}"/ejob-restore-* ]]; then cleanup_file "${plain_path}"; fi
  local checksum
  checksum="$(file_checksum "${artifact}")"
  write_result true "${OUTPUT_DIR}" "${STORAGE_PATH}" "$(file_size "${artifact}")" "${checksum}" "" ""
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
  write_result false "${OUTPUT_DIR:-.}" "${STORAGE_PATH:-}" 0 "" "RESTORE_FILES_FAILED" "file restore failed"
  exit 1
fi
