#!/usr/bin/env bash
set -Eeuo pipefail
source "$SCRIPT_DIR/../common/common.sh"
source "$SCRIPT_DIR/../common/postgresql-tools.sh"
backup_id="" output_dir="" storage_path="" decrypted_archive=""
filename=ejobsheet-postgresql.dump
while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id) backup_id="$2" ;;
    --output-dir) output_dir="$2" ;;
    --storage-path) storage_path="$2" ;;
    --scope|--target-environment|--restore-id) ;;
    *) echo "unsupported argument: $1" >&2; exit 2 ;;
  esac
  shift 2
done

run_docker() (
  local tool="$1" archive="$2"
  local docker="${EJOB_BACKUP_DOCKER_PATH:-docker}" container="${EJOB_BACKUP_DOCKER_CONTAINER:?}"
  local remote="${EJOB_BACKUP_DOCKER_TASK_DIR:-/tmp/ejob-backup-${BASHPID}}"
  [[ "$container" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ && "$remote" =~ ^/tmp/ejob-backup-[a-zA-Z0-9]+$ ]]
  "$docker" exec "$container" sh -c 'umask 077; mkdir -p "$1"' sh "$remote"
  trap '"$docker" exec "$container" rm -f "$remote/database.dump" "$remote/run.sh" "$remote/tools.sh" "$remote/pid" >/dev/null 2>&1; "$docker" exec "$container" rmdir "$remote" >/dev/null 2>&1 || true' EXIT
  "$docker" cp "$SCRIPT_DIR/../docker/run-postgresql.sh" "$container:$remote/run.sh"
  "$docker" cp "$SCRIPT_DIR/../common/postgresql-tools.sh" "$container:$remote/tools.sh"
  if [[ "$operation" == restore ]]; then
    "$docker" cp "$archive" "$container:$remote/database.dump"
  fi
  "$docker" exec -e PGHOST -e PGPORT -e PGUSER -e PGDATABASE -e PGPASSWORD \
    -e PGTARGETSESSIONATTRS -e PGCONNECT_TIMEOUT "$container" bash "$remote/run.sh" "$operation" \
    "${EJOB_BACKUP_TIMEOUT_SECONDS:-14400}" "$tool" "$remote"
  if [[ "$operation" == backup ]]; then
    "$docker" cp "$container:$remote/database.dump" "$archive"
  fi
)

run_tool() {
  if [[ "${EJOB_BACKUP_EXECUTION_MODE:-native}" == docker ]]; then
    run_docker "$@"
  else
    postgresql_tool "$operation" "$@"
  fi
}

run() {
  umask 077
  require_value "$backup_id" "--backup-id is required" >/dev/null
  require_value "$output_dir" "--output-dir is required" >/dev/null
  ensure_directory "$output_dir"
  export PGHOST="${EJOB_BACKUP_DB_HOST:?}" PGPORT="${EJOB_BACKUP_DB_PORT:?}" PGUSER="${EJOB_BACKUP_DB_USERNAME:?}"
  export PGDATABASE="${EJOB_BACKUP_DB_NAME:?}" PGPASSWORD="${EJOB_BACKUP_DB_PASSWORD:-}"
  export PGTARGETSESSIONATTRS=read-write PGCONNECT_TIMEOUT=5

  local artifact plain_path
  if [[ "$operation" == backup ]]; then
    artifact="$output_dir/$filename"
    run_tool "${EJOB_BACKUP_PG_DUMP_PATH:-pg_dump}" "$artifact"
    artifact="$(protect_artifact "$artifact")"
    printf '1
' > "$output_dir/control-data-excluded.v3"
    storage_path="$output_dir"
  else
    require_value "$storage_path" "--storage-path is required" >/dev/null
    artifact="$storage_path/$filename"
    if [[ ! -f "$artifact" ]]; then artifact="$artifact.enc"; fi
    [[ -f "$artifact" && -f "$storage_path/control-data-excluded.v3" ]] || {
      echo "Compatible PostgreSQL backup artifact was not found" >&2
      return 1
    }
    plain_path="$(unprotect_artifact "$artifact")"
    if [[ "$plain_path" != "$artifact" ]]; then
      decrypted_archive="$plain_path"
      trap 'cleanup_file "$decrypted_archive"' EXIT
    fi
    run_tool "${EJOB_BACKUP_PG_RESTORE_PATH:-pg_restore}" "$plain_path"
    if [[ "$plain_path" != "$artifact" ]]; then
      cleanup_file "$plain_path"
      trap - EXIT
    fi
  fi
  write_result true "$output_dir" "$storage_path" "$(file_size "$artifact")" "$(file_checksum "$artifact")" "" ""
}

set +e
(set -Eeuo pipefail; run)
status=$?
set -e
if [[ "$status" -ne 0 ]]; then
  if [[ "$operation" == backup && -n "$output_dir" ]]; then
    cleanup_file "$output_dir/$filename"
    cleanup_file "$output_dir/$filename.enc"
    cleanup_file "$output_dir/control-data-excluded.v3"
  fi
  write_result false "${output_dir:-.}" "$storage_path" 0 "" "POSTGRESQL_${operation^^}_FAILED" "PostgreSQL $operation failed"
  exit 1
fi
