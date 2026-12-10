#!/usr/bin/env bash
# Run from the extracted package, as the same ordinary user for every release.
set -euo pipefail
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
(( EUID != 0 )) || fail 'Run as the plike deployment user.'
src=$(cd "$(dirname "$0")" && pwd -P)
root=$(realpath -m -- "${EJOB_HOME:-$HOME/ejobsheet-test}")
[[ $root =~ ^/[A-Za-z0-9_./-]+$ && $root != / ]] || fail 'Invalid EJOB_HOME'
export EJOB_HOME="$root"
[[ -d $root && ! -O $root ]] && fail 'Deployment directory belongs to another user.'
mkdir -p "$root"
exec 9>"$root/manage.lock"
flock -n 9 || fail 'Another deployment or management operation is in progress.'
target=$(cat "$src/RELEASE")
previous=''
if [[ -L $root/current ]]; then
    [[ -f $root/.local-test-layout && -f $root/current/RELEASE ]] || fail 'Unexpected existing installation.'
    previous=$(cat "$root/current/RELEASE")
fi
shared=$root/shared
cfg=$shared/config/application-prod.properties
manage() { bash "$src/manage.sh" "$@"; }
pgbin=$(command -v pg_config || true)
if [[ -n $pgbin ]]; then export PATH="$(pg_config --bindir):$PATH"; fi
for tool in pg_ctl initdb psql redis-cli redis-server openssl java ss curl; do
    command -v "$tool" >/dev/null || fail "Missing $tool. Set PATH to the installed binaries."
done
manage install
if [[ ! -e $root/.data-ready && ( -z $previous || $previous == "$target" ) ]]; then
    host=${EJOB_PUBLIC_HOST:-10.232.82.15}
    [[ $host =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || fail 'Specify a DNS name or IPv4 address.'
    if [[ ! -f $shared/postgresql/PG_VERSION ]]; then
        port=${EJOB_BACKEND_PORT:-8080}
        [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port >= 1024 && port <= 65535 && port != 8088 )) || fail 'Invalid backend port.'
        sed -i -e "s|^ejob.cors.allowed-origins=.*|ejob.cors.allowed-origins=https://$host:8088|" -e "s|^server.port=.*|server.port=$port|" "$cfg"
    fi
    tls=$shared/tls
    if [[ ! -e $tls/fullchain.pem && ! -e $tls/server.key && ! -L $tls/fullchain.pem && ! -L $tls/server.key ]]; then
        if [[ -n ${EJOB_TLS_CERT:-} || -n ${EJOB_TLS_KEY:-} ]]; then
            [[ -r ${EJOB_TLS_CERT:-} && -r ${EJOB_TLS_KEY:-} ]] || fail 'Supply both readable TLS files.'
            ln -s "$(realpath "$EJOB_TLS_CERT")" "$tls/fullchain.pem"
            ln -s "$(realpath "$EJOB_TLS_KEY")" "$tls/server.key"
        else
            [[ ${EJOB_TEST_CERT:-0} == 1 ]] || fail 'Supply EJOB_TLS_CERT and EJOB_TLS_KEY, or explicitly select EJOB_TEST_CERT=1 for a test certificate.'
            san=DNS:$host
            [[ $host =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && san=IP:$host
            openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=$host" -addext "subjectAltName=$san" -keyout "$tls/server.key" -out "$tls/fullchain.pem"
        fi
    fi
    manage check
    manage init
else
    [[ -e $root/.data-ready && -s $shared/postgresql/PG_VERSION ]] || fail 'Existing database is incomplete. Restore or inspect before proceeding.'
fi
pgport=$(sed -n 's/^ejob.backup.postgresql.port=//p' "$cfg")
db() {
    PGPASSWORD=$(<"$shared/config/credentials/spring.datasource.password") PGCONNECT_TIMEOUT=5 psql -XAtw -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$pgport" -U ejobsheet_app -d ejobsheet -c "$1"
}
if [[ -n $previous && $previous != "$target" ]]; then
    [[ -z $(find "$shared/postgresql" -type l -print -quit) ]] || fail 'External PostgreSQL storage requires a DBA-coordinated backup.'
    # Check the configured NGINX, credentials, and current database while the old code is active.
    manage check
    manage init
    db "SELECT CASE WHEN EXISTS (SELECT FROM flyway_schema_history WHERE NOT success OR version !~ '^[0-9]+$' OR version::integer > 22) THEN 0 ELSE 1 END" | grep -qx 1 || fail 'Unexpected Flyway history. Inspect before deploying.'
    backups=$root/upgrade-backups
    mkdir -p "$backups"
    save=$(mktemp -d "$backups/from-$previous.XXXXXXXX")
    manage stop
    echo "Saving stopped PostgreSQL, Redis, files, credentials and local configuration in $save"
    tar -czf "$save/shared.tar.gz.partial" -C "$root" shared
    tar -tzf "$save/shared.tar.gz.partial" >/dev/null
    mv "$save/shared.tar.gz.partial" "$save/shared.tar.gz"
    (cd "$save" && sha256sum shared.tar.gz > SHA256SUMS)
    printf '%s\n' "$previous" > "$save/RELEASE"
    manage use "$target"
fi
manage start
manage status
versions=$(db "SELECT string_agg(version, ',' ORDER BY installed_rank) FROM flyway_schema_history WHERE success AND version IS NOT NULL")
[[ $versions == "$(seq -s, 1 22)" ]] || fail "Unexpected Flyway history: $versions"
pin=$(openssl x509 -in "$shared/tls/fullchain.pem" -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256 -binary | openssl base64 -A)
probe=(curl --noproxy '*' -fkSs --max-time 12 --pinnedpubkey "sha256//$pin")
"${probe[@]}" https://127.0.0.1:8088/ | cmp -s - "$root/current/web/index.html" || fail 'HTTPS homepage verification failed.'
"${probe[@]}" https://127.0.0.1:8088/api/v1/auth/sso/status | grep -Eq '"success"[[:space:]]*:[[:space:]]*true' || fail 'HTTPS API verification failed.'
echo "Ready: $target, Flyway V22, HTTPS 8088."
if [[ $(db 'SELECT count(*) FROM user_account') == 0 ]]; then
    if [[ -t 0 ]]; then manage manager "${EJOB_MANAGER:-admin}"; else echo "Create the first Manager from a terminal: bash \"$root/current/manage.sh\" manager admin"; fi
fi
