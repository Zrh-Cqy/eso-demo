#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../common/common.sh"

BACKUP_ID=""
SCOPE="DATABASE_FILES"
OUTPUT_DIR=""
SOURCE_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id) BACKUP_ID="$2"; shift 2 ;;
    --scope) SCOPE="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --source-dir) SOURCE_DIR="$2"; shift 2 ;;
    *) echo "unsupported argument: $1" >&2; exit 2 ;;
  esac
done

run() {
  require_value "${BACKUP_ID}" "--backup-id is required" >/dev/null
  ensure_directory "${OUTPUT_DIR}"
  require_value "${SOURCE_DIR}" "--source-dir is required" >/dev/null
  [[ -d "${SOURCE_DIR}" ]] || { echo "source directory does not exist" >&2; return 1; }

  local archive_path="${OUTPUT_DIR}/ejobsheet-files.tar.gz"
  tar -czf "${archive_path}" -C "${SOURCE_DIR}" .
  local artifact_path
  artifact_path="$(protect_artifact "${archive_path}")"
  local checksum
  checksum="$(file_checksum "${artifact_path}")"
  write_result true "${OUTPUT_DIR}" "${OUTPUT_DIR}" "$(file_size "${artifact_path}")" "${checksum}" "" ""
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
  write_result false "${OUTPUT_DIR:-.}" "${OUTPUT_DIR:-}" 0 "" "BACKUP_FILES_FAILED" "file backup failed"
  exit 1
fi
