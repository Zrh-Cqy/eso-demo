# Sourced by manage.sh while the deployment lock is held.
pgdata=$shared/postgresql
rdata=$shared/redis
creds=$cfg/credentials
pgsocket=$run/pgsocket
redis_socket=$run/redis.sock
redis_conf=$run/redis.conf

property() { sed -n "s/^${1//./\\.}=//p" "$props"; }
pgport=$(property ejob.backup.postgresql.port)
rport=$(property spring.data.redis.port)
for p in "$pgport" "$rport"; do
    [[ $p =~ ^[1-9][0-9]{0,4}$ ]] && (( p >= 1024 && p <= 65535 && p != 8088 && p != port )) || die 'Invalid or overlapping local data port.'
done
[[ $rport != "$pgport" &&
   $(property spring.datasource.url) == "jdbc:postgresql://127.0.0.1:$pgport/ejobsheet" &&
   $(property spring.datasource.username) == ejobsheet_app &&
   $(property ejob.backup.postgresql.host) == 127.0.0.1 &&
   $(property ejob.backup.postgresql.database) == ejobsheet &&
   $(property spring.data.redis.host) == 127.0.0.1 ]] || die 'Check local DB/Redis endpoints in application-prod.properties.'
[[ ${#pgsocket} -lt 90 && ${#redis_socket} -lt 105 ]] || die 'Use a shorter installation path for private sockets.'

pg_up() { [[ -f $pgdata/PG_VERSION ]] && pg_ctl -D "$pgdata" status >/dev/null 2>&1; }
rcli() { REDISCLI_AUTH=$(<"$creds/spring.data.redis.password") redis-cli --raw -s "$redis_socket" "$@"; }
redis_up() {
    [[ -S $redis_socket ]] && rcli INFO server 2>/dev/null | tr -d '\r' | grep -Fx "config_file:$redis_conf" >/dev/null
}
start_pg() {
    if ! pg_up; then
        occupied "$pgport" && die "PostgreSQL port $pgport is occupied."
        mkdir -p "$pgsocket"
        pg_ctl -D "$pgdata" -l "$run/logs/postgresql.log" -o "-h 127.0.0.1 -p $pgport -k $pgsocket" -w start 9>&-
    fi
}
app_db_check() {
    PGPASSWORD=$(<"$creds/spring.datasource.password") PGCONNECT_TIMEOUT=4 psql -X -w -h 127.0.0.1 -p "$pgport" -U ejobsheet_app -d ejobsheet -v ON_ERROR_STOP=1 -Atqc 'SELECT 1' | grep -Fxq 1
}
start_redis() {
    if ! redis_up; then
        occupied "$rport" && die "Redis port $rport is occupied."
        local pass
        pass=$(<"$creds/spring.data.redis.password")
        [[ $pass =~ ^[a-f0-9]{64}$ ]] || die 'Restore generated Redis credential.'
        cat > "$redis_conf.new" <<EOF
bind 127.0.0.1
protected-mode yes
port $rport
unixsocket $redis_socket
unixsocketperm 700
daemonize yes
pidfile $run/redis.pid
logfile $run/logs/redis.log
dir $rdata
appendonly yes
appendfsync everysec
requirepass $pass
EOF
        mv "$redis_conf.new" "$redis_conf"
        redis-server "$redis_conf" 9>&-
        for ((j=0;j<60;j++)); do redis_up && break; sleep 1; done
        redis_up || die "Redis failed to start. See $run/logs/redis.log"
    fi
    [[ $(REDISCLI_AUTH=$(<"$creds/spring.data.redis.password") redis-cli --raw -h 127.0.0.1 -p "$rport" PING) == PONG ]] || die 'Redis TCP authentication failed.'
}
check_storage() {
    [[ -s $pgdata/PG_VERSION && -d $rdata && -f $rdata/appendonly.aof ]] || die 'Persistent data missing; restore the installation backup.'
}
start_data() {
    [[ -f $root/.data-ready ]] || die 'Run init first.'
    check_storage
    start_pg
    app_db_check || die 'Application DB login failed.'
    start_redis
}
init_data() {
    if [[ -f $root/.data-ready ]]; then start_data; return; fi
    command -v initdb pg_ctl psql redis-server redis-cli >/dev/null || die 'Check PostgreSQL and Redis tools in PATH.'
    occupied "$pgport" && ! pg_up && die "Port $pgport is occupied by another service."
    occupied "$rport" && ! redis_up && die "Port $rport is occupied by another service."
    if [[ ! -f $pgdata/PG_VERSION ]]; then
        [[ ! -e $pgdata ]] || die "Incomplete cluster in $pgdata. Inspect before retry."
        local stage
        stage=$(mktemp -d "$shared/.pg-init.XXXXXXXX")
        initdb -D "$stage" --username=ejob_test_owner --auth=scram-sha-256 --pwfile="$creds/pg-bootstrap-password" --encoding=UTF8 --no-locale
        mv -T "$stage" "$pgdata"
    fi
    start_pg
    # Use only the instance's private socket for provisioning. SQL receives the
    # password file path; the password itself is never passed on the command line.
    PGPASSWORD=$(<"$creds/pg-bootstrap-password") psql -X -w -h "$pgsocket" -p "$pgport" -U ejob_test_owner -d postgres -v ON_ERROR_STOP=1 -v pwfile="$creds/spring.datasource.password" <<'SQL'
SET password_encryption = 'scram-sha-256';
SELECT format('CREATE ROLE ejobsheet_app LOGIN PASSWORD %L', pg_read_file(:'pwfile'))
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='ejobsheet_app') \gexec
SELECT 'CREATE DATABASE ejobsheet OWNER ejobsheet_app'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname='ejobsheet') \gexec
SQL
    app_db_check || die 'Test database login failed.'
    mkdir -p "$rdata"
    start_redis
    check_storage
    touch "$root/.data-ready"
    echo 'Local test database, application role and Redis are ready.'
}
status_data() {
    local rc=0
    if pg_up && app_db_check; then echo "PostgreSQL UP on 127.0.0.1:$pgport"; else echo 'PostgreSQL unavailable'; rc=1; fi
    if redis_up; then echo "Redis UP on 127.0.0.1:$rport"; else echo 'Redis unavailable'; rc=1; fi
    return "$rc"
}
stop_data() {
    if [[ -S $redis_socket ]]; then
        redis_up || die 'Cannot verify Redis ownership; check its log and credentials.'
        rcli SHUTDOWN SAVE
        for ((j=0;j<30;j++)); do [[ ! -S $redis_socket ]] && break; sleep 1; done
        [[ ! -S $redis_socket ]] || die 'Redis did not stop.'
    fi
    if pg_up; then pg_ctl -D "$pgdata" -m fast -w stop; fi
}

