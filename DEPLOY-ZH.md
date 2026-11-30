# PLIKE 离线功能测试部署（普通账号）

本包基于应用构建 376fb25。部署只需传入 tar.gz；本说明可在本机查阅。服务器使用已安装的 PostgreSQL 13、Redis 6.2、Java 17 和 NGINX。部署账号自己运行四个进程。已有系统数据库或旧 Demo 不会自动迁入。每处命令均在 PLIKE 的 Bash 终端运行。

## 1. 解压与准备

在自己的上传目录中执行。用同一 Linux 账号部署和更新。所有版本使用同一个 EJOB_HOME；首次用空目录，位于本地持久磁盘（不可放在临时目录或网络共享）。默认 $HOME/ejobsheet-test。请使用短路径，只含英文、数字、点、斜杠、下划线和连字符。安装目录须与解压目录分开。

```bash
tar -xzf ejobsheet-plike-test-376fb25.tar.gz
cd ejobsheet-plike-test-376fb25
sha256sum --quiet -c SHA256SUMS
export EJOB_HOME="$HOME/ejobsheet-test"
M="$EJOB_HOME/current/manage.sh"
S="$EJOB_HOME/shared"
for x in initdb pg_ctl psql pg_dump pg_restore redis-server redis-cli java openssl curl ss flock; do command -v "$x" || echo "缺少 $x"; done
command -v nginx || ls -l /usr/sbin/nginx
ss -lnt '( sport = :15432 or sport = :16379 or sport = :8080 or sport = :8088 )'
bash manage.sh install
```

PostgreSQL 工具如在非标准目录，将其 bin 目录加入 PATH；保证 initdb、pg_ctl、psql、备份工具同一主版本。NGINX 默认使用 PATH 内 nginx 或 /usr/sbin/nginx，可设置 NGINX_BIN。以后登录先重新设置 EJOB_HOME、M、S 及自定义的 PATH。

## 2. 配置 HTTPS 和本机端口

编辑 "$S/config/application-prod.properties"。将 ejob.cors.allowed-origins 改成浏览器实际访问的来源，如 https://10.232.82.15:8088。应用默认 127.0.0.1:8080，PostgreSQL 默认 127.0.0.1:15432，Redis 默认 127.0.0.1:16379，仅 NGINX 监听对外 HTTPS 8088。若内部端口冲突，首次 init 前调整：数据库端口同时修改 spring.datasource.url 与 ejob.backup.postgresql.port，Redis 改 spring.data.redis.port，后端改 server.port。三者互不重复，保留本机地址、库名和用户名。

将已有证书完整链和配套私钥放到部署账号可读的位置；新安装时可按以下方式链接，替换为现场实际路径。
```bash
ln -s /actual/path/fullchain.pem "$S/tls/fullchain.pem"
ln -s /actual/path/server.key "$S/tls/server.key"
bash "$M" check
```

如果仅用于测试且 IT 同意使用自签证书，可代替上面的链接步骤，在首次部署的空 tls 目录中执行下列命令。IP 改为浏览器访问的实际 IP；使用域名时 SAN 改为 DNS:实际域名。让测试终端按 IT 策略信任公有证书；私钥仅留服务器。登录加密依赖浏览器可信的 HTTPS。
```bash
IP=10.232.82.15
( set -e; test ! -e "$S/tls/server.key"; test ! -L "$S/tls/server.key"; test ! -e "$S/tls/fullchain.pem"; test ! -L "$S/tls/fullchain.pem"
  umask 077
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=$IP" -addext "subjectAltName=IP:$IP" -keyout "$S/tls/server.key" -out "$S/tls/fullchain.pem" )
bash "$M" check
```

## 3. 自动初始化、首次登录

```bash
bash "$M" init
bash "$M" backend
bash "$M" manager admin
bash "$M" start
bash "$M" status
```

init 在本机生成随机独立凭据、登录密钥，初始化并启动私有 PostgreSQL 和 Redis，创建 ejobsheet 库及独立的 ejobsheet_app 登录角色。backend 会运行 Flyway 建表并等待健康检查。manager admin 在交互终端设置首位应用 Manager 的密码，空用户表只需做一次。start 接管空闲的 8088；若原 Demo 正占用，先由其属主以原脚本停止，再执行 start。status 应报告 java、nginx、PostgreSQL、Redis 均在运行。浏览器打开实际 HTTPS 地址的 /#/login，首次登录按提示改密。

```bash
URL=https://10.232.82.15:8088
curl -fsS "$URL/" -o /dev/null
curl -fsS "$URL/api/v1/auth/sso/status"
```
受控自签测试可给 curl 加 --cacert "$S/tls/fullchain.pem"；IT 签发时使用被信任的公司 CA。测试时可登录并新建一项有辨识度的数据，供更新后复查。

## 4. 日常与更新

停启四个服务：
```bash
bash "$M" stop
bash "$M" start
bash "$M" status
```

持久数据集中在 shared/postgresql（完整集群）、shared/redis（AOF 和快照）、shared/files、shared/config、shared/login-keys、shared/tls 等。releases 存放程序，current 指向当前版本。停止、启动或切换程序版本会保留 shared。Redis 使用 AOF everysec，正常 stop 会同步保存；意外断电仍可能丢失最近约一秒写入。服务器重启后使用相同账号和 EJOB_HOME 再 start。

更新时将新包解压到独立目录，进入该目录。仅使用同系列测试包。先暂存、再停机备份和切换：
```bash
OLD=$(cat "$EJOB_HOME/current/RELEASE")
NEW=$(cat ./RELEASE)
bash manage.sh install
bash "$M" stop
# 确保四个进程已停止后，用空间充足的持久位置备份
(umask 077; tar -czf "$HOME/ejobsheet-test-before-$(date +%Y%m%d-%H%M%S).tar.gz" -C "$EJOB_HOME" .)
bash "$M" use "$NEW"
bash "$M" check
bash "$M" start
bash "$M" status
```
每条成功后再继续，保留 OLD 及备份路径。备份包括数据和凭据，限制读取。如果 tls 为符号链接，另行保留其目标。更新沿用已有测试库、Redis 文件、凭据及 Manager；按新版本说明合并配置。用原账号登录并检查更新前的数据。若仅程序需回退且旧程序兼容当前库，stop 后执行 bash "$M" use "$OLD" 再 start。若迁移不兼容，停机后保留现场目录，把更新前的完整备份恢复至原绝对路径，再启动；备份以后的数据需单独处理。现有自管系统库安装版请使用独立目录进行本次测试。

## 5. 排障

- 缺命令：按第 1 节核对可执行文件和 PATH。PostgreSQL 工具和数据目录主版本须一致。
- 端口冲突：用第 1 节 ss 查看。使用独占的高位端口，核实原进程归属；已有实例运行时需先用原配置 stop 再改端口。
- 认证失败或提示数据文件缺失：确认 Linux 账号和 EJOB_HOME；保留目录，核对磁盘挂载与凭据，恢复同一备份点。重复 init 可继续中断的初始化；首次成功后不再重建库或轮换密码。
- 检查 "$EJOB_HOME/run/logs/" 中的 postgresql.log、redis.log、backend.log、nginx-error.log。NGINX 报证书或权限错误时检查证书可读性和 SELinux 记录；不要公开配置和凭据文件。
- 本机 HTTPS 可用而测试人员访问失败：让 IT 检查到 8088 的网络、主机防火墙及证书信任。SSH 登出后进程被清理时，请 IT 确认账号的进程保留策略。
