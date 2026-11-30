#!/usr/bin/env bash
postgresql_tool() {
  local operation="$1" tool="$2" archive="$3"
  if [[ "$operation" == backup ]]; then
    "$tool" --no-password --format=custom --file="$archive" \
      --exclude-table=public.backup_policy \
      --exclude-table=public.backup_record \
      --exclude-table=public.backup_job \
      --exclude-table=public.backup_job_event \
      --exclude-table=public.restore_record \
      --exclude-table=public.backup_common_settings \
      --exclude-table=public.backup_execution_guard \
      --exclude-table=public.backup_business_write \
      --exclude-table=public.backup_submission \
      --exclude-table=public.flyway_schema_history \
      --dbname="$PGDATABASE"
  else
    "$tool" --no-password --clean --if-exists --single-transaction --exit-on-error \
      --no-owner --no-privileges --no-tablespaces --dbname="$PGDATABASE" "$archive"
  fi
}
