#!/usr/bin/env bash
set -euo pipefail
umask 077
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
(( EUID != 0 )) || die 'Run as the deployment account.'
src=$(cd -- "$(dirname -- "$0")" && pwd -P)
root=$(realpath -m -- "${EJOB_HOME:-$HOME/ejobsheet-test}")
[[ $root =~ ^/[a-zA-Z0-9_./-]+$ && $root != / ]] || die 'Choose an application path containing only letters, digits, / . _ or -'
cur=$root/current; shared=$root/shared; cfg=$shared/config; run=$root/run; rel=$root/releases
props=$cfg/application-prod.properties
cmd=${1:-help}
case "$cmd" in
    install) mkdir -p "$root" ;;
    help) echo 'manage.sh install | init | check | backend | start | status | stop | use RELEASE | manager USER'; exit 0 ;;
    *) [[ -d $run ]] || die 'Run install first.' ;;
esac
if [[ ! /proc/$$/fd/9 -ef $root/manage.lock ]]; then exec 9>"$root/manage.lock"; fi
flock -n 9 || die 'Another deployment operation is running.'
switch_release() {
    local link=$run/current.new
    ln -sfnT "$rel/$1" "$link"
    mv -Tf "$link" "$cur"
}
if [[ $cmd == install ]]; then
    (cd "$src" && sha256sum --quiet -c SHA256SUMS) || die 'Package checksum failed.'
    if [[ ! -f $root/.local-test-layout ]]; then
        [[ -z $(find "$root" -mindepth 1 -maxdepth 1 ! -name manage.lock -print -quit) ]] || die 'Use an empty, dedicated test installation directory.'
        touch "$root/.local-test-layout"
    fi
    mkdir -p "$rel" "$cfg/credentials" "$shared"/{files,backups,tmp,snowflake,login-keys,tls} "$run"/{temp,logs}
    id=$(cat "$src/RELEASE")
    [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 'Invalid release ID.'
    if [[ -e $rel/$id ]]; then
        cmp -s "$src/SHA256SUMS" "$rel/$id/SHA256SUMS" && (cd "$rel/$id" && sha256sum --quiet -c SHA256SUMS) || die 'Existing release differs; use a new release ID.'
    else
        stage=$(mktemp -d "$rel/.install.XXXXXXXX"); trap 'rm -rf -- "$stage"' EXIT
        cp -R -- "$src"/{RELEASE,SHA256SUMS,manage.sh,deploy.sh,DEPLOY-ZH.md,backend.jar,first-manager.jar,backup,web,config} "$stage/"
        (cd "$stage" && sha256sum --quiet -c SHA256SUMS)
        chmod u+x "$stage"/backup/{common,linux}/*.sh
        mv -T "$stage" "$rel/$id"
    fi
    [[ -L $cur ]] || switch_release "$id"
    if [[ ! -e $props ]]; then
        sed "s|@ROOT@|$root|g" "$cur/config/application-prod.properties.in" > "$props.new"
        mv "$props.new" "$props"
    fi
    echo "Installed $id. Active: $(readlink "$cur"). Configuration: $props"
    exit 0
fi
[[ -f $cur/RELEASE ]] || die 'Active release missing.'
active=$(readlink -f "$cur")
launcher=org.springframework.boot.loader.launch.PropertiesLauncher
export EJOB_SNOWFLAKE_STATE_DIR=$shared/snowflake
nginx_bin=${NGINX_BIN:-$(command -v nginx || echo /usr/sbin/nginx)}
port=$(sed -n 's/^server\.port=//p' "$props")
[[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 && port != 8088 )) || die 'Invalid server.port'
live() {
    local file=$run/$1.pid pid args
    [[ -r $file ]] && read -r pid < "$file" && [[ $pid =~ ^[1-9][0-9]*$ && -O /proc/$pid ]] || return 1
    if [[ $1 == java ]]; then
        grep -zFxq -- "$active/backend.jar" "/proc/$pid/cmdline"
    else
        args=$(tr '\0' ' ' < "/proc/$pid/cmdline")
        [[ $args == "nginx: master process "* && $args == *" -c $run/nginx.conf "* ]]
    fi
}
occupied() { local listeners; listeners=$(ss -H -lnt "sport = :$1") || die 'Cannot inspect listeners'; [[ -n $listeners ]]; }
[[ -f $root/.local-test-layout ]] || die 'Not a local test installation.'
source "$active/config/local-data.sh"
healthy() { curl --noproxy '*' -fsS --max-time 3 "http://127.0.0.1:$port/actuator/health" 2>/dev/null | grep -Eq '"status"[[:space:]]*:[[:space:]]*"UP"'; }
stop_one() {
    local name=$1 pid
    if live "$name"; then
        read -r pid < "$run/$name.pid"
        kill -TERM "$pid"
        for ((i=0;i<60;i++)); do live "$name" || break; sleep 1; done
        if live "$name"; then die "$name failed to stop. Check $run/logs"; fi
    fi
    rm -f -- "$run/$name.pid"
}
backend() {
    start_data
    if live java; then healthy || die 'Backend process exists but is unhealthy.'; return; fi
    occupied "$port" && die "Port $port is already in use."
    (cd "$shared" && exec nohup java "-Djava.io.tmpdir=$shared/tmp" -jar "$active/backend.jar" --spring.profiles.active=prod "--spring.config.additional-location=file:$cfg/") 9>&- </dev/null >>"$run/logs/backend.log" 2>&1 &
    local pid=$!
    echo "$pid" > "$run/java.pid"
    for ((i=0;i<150;i++)); do
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        if live java && healthy; then echo "Backend UP on 127.0.0.1:$port"; return; fi
        sleep 1
    done
    stop_one java
    die "Backend startup failed. See $run/logs/backend.log"
}
nginx_cmd() { "$nginx_bin" -e stderr -p "$run/" -c "$run/nginx.conf" "$@" 9>&-; }
check_nginx() {
    sed -e "s|@ROOT@|$root|g" -e "s|@PORT@|$port|g" "$cur/config/nginx.conf.in" > "$run/nginx.conf.new"
    mv "$run/nginx.conf.new" "$run/nginx.conf"
    nginx_cmd -t
}
case "$cmd" in
    init)
        dir=$cfg/credentials
        for name in pg-bootstrap-password spring.datasource.password spring.data.redis.password ejob.auth.jwt-secret backup-key; do
            if [[ -e $dir/$name ]]; then [[ -s $dir/$name ]] || die "Empty secret: $name"; continue; fi
            [[ ! -e $root/.data-ready && ! -e $pgdata/PG_VERSION ]] || die "Restore missing secret: $name"
            value=$(openssl rand -hex 32)
            [[ -n $value ]] || die 'Empty secret'
            printf %s "$value" > "$dir/$name.new"; mv "$dir/$name.new" "$dir/$name"; unset value
        done
        if [[ -z $(ls -A "$shared/login-keys") ]]; then
            [[ ! -e $root/.data-ready ]] || die 'Restore missing login keys.'
            java -Dloader.main=com.dingchi.ejobsheet.modules.auth.service.PasswordKeyFiles -cp "$active/backend.jar" "$launcher" "$shared/login-keys" pwd-key-001
        else
            echo "Preserved existing login keys in $shared/login-keys"
        fi
        init_data ;;
    check) check_nginx ;;
    backend) backend ;;
    start)
        check_nginx
        if ! live nginx; then occupied 8088 && die '8088 is occupied. Stop the previous listener through its owner.'; fi
        backend
        if ! live nginx; then nginx_cmd; fi
        live nginx || die "NGINX startup failed. See $run/logs/nginx-error.log"
        echo 'NGINX serving HTTPS on 8088' ;;
    status)
        for name in java nginx; do
            if live "$name"; then echo "$name running (PID $(cat "$run/$name.pid"))"; else echo "$name stopped"; fi
        done
        echo "Release: $(basename "$active")"
        status_data
        if live java && healthy && live nginx; then exit 0; else exit 1; fi ;;
    stop) stop_one nginx; stop_one java; stop_data ;;
    use)
        id=${2:-}; [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && -f $rel/$id/RELEASE ]] || die 'Unknown release'
        if live java || live nginx; then die 'Stop the running release before switching.'; fi
        (cd "$rel/$id" && sha256sum --quiet -c SHA256SUMS)
        switch_release "$id"; echo "Selected $id" ;;
    manager) [[ -n ${2:-} ]] || die 'Supply an initial username'
        java "-Dloader.path=$active/first-manager.jar" -Dloader.main=FirstManager -cp "$active/backend.jar" "$launcher" "$cfg" "$2" ;;
    *) die "Unknown command: $cmd" ;;
esac
