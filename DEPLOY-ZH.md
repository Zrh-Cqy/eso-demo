# plike 普通账号一键部署与增量升级

应用提交 31a1805d6afba2efcca8a953e2054f4e86dd65fa，发布标识 31a1805-test1。适用于原 ejobsheet-plike-test-376fb25 离线包创建的单机环境，也可首次安装。接入端口 HTTPS 8088。使用原部署账号，全程无需 sudo。

## 已运行旧包 · 一键升级

将新 tar.gz 传到 plike 上的可写目录，解压到与旧包分开的目录。升级前记录当前目录及版本，确保可用空间足以同时容纳新版本、整个 shared 目录的停机备份和数据库迁移临时空间。

```bash
export EJOB_HOME="$HOME/ejobsheet-test"    # 旧安装若自定义过，请使用原绝对路径
cat "$EJOB_HOME/current/RELEASE"
du -sh "$EJOB_HOME/shared"
df -h "$EJOB_HOME"
tar xzf ejobsheet-plike-test-31a1805.tar.gz
cd ejobsheet-plike-test-31a1805
bash deploy.sh
```

预期原版本为 376fb25-test2。首次运行旧版本的目录必须保留 .local-test-layout 和 .data-ready 两个标记。若找不到原 RELEASE，先核实安装位置。使用新的空目录会创建独立实例。命令会校验并暂存程序，核对原库，停止旧服务，在 upgrade-backups 下完整备份 shared，再切换版本。Flyway 根据原库迁移记录补齐 V2–V22，并在启动后核对版本、首页及 HTTPS API。升级保留原数据库、Redis、管理员、附件、配置、证书和密钥。业务数据按各版迁移规则转换。程序文件随包整体替换。数据库备份和迁移期间有停机时间。

成功提示为 `Ready: 31a1805-test1, Flyway V22, HTTPS 8088.`。使用原地址和原账号登录。重复执行同版本会校验安装并确认服务状态；已成功的数据库迁移只执行一次。

## 首次部署

同一台主机已有的测试包使用旧包升级步骤。空环境请先由 IT 确认 RHEL 9 x86_64 已提供 Java 17、PG 13.23 服务端及客户端工具、Redis 6.2.22 服务端及客户端、带 TLS 的 NGINX 1.20.1、OpenSSL、curl、ss、flock、tar 及常用 GNU 工具。当前账号可运行这些工具；PostgreSQL 的 initdb、pg_ctl 和 psql 需来自同一版本。默认需要本机空闲 8080、15432、16379，对客户网段仅开放 8088；证书、公司网络及 SELinux 授权由 IT 负责。沿用原测试包普通账号管理本机数据库的方式。

```bash
tar xzf ejobsheet-plike-test-31a1805.tar.gz
cd ejobsheet-plike-test-31a1805
export EJOB_HOME="$HOME/ejobsheet-test"
export EJOB_PUBLIC_HOST=10.232.82.15       # 用户访问的实际 DNS 名或 IPv4
export EJOB_TLS_CERT=/实际路径/fullchain.pem
export EJOB_TLS_KEY=/实际路径/server.key
bash deploy.sh
```

使用 IT 授权读取的 PEM 完整证书链及匹配私钥。脚本建立本地链接，原证书文件需持续可读。隔离演示环境可用 `EJOB_TEST_CERT=1 bash deploy.sh` 显式生成 90 天测试证书（先取消两个 EJOB_TLS 变量），客户端需信任该证书。自定义的 NGINX 可通过 NGINX_BIN 指定，首次安装可用 EJOB_BACKEND_PORT 指定本机 Java 端口。首次部署会初始化本机专用库并执行 V1–V22，生成独立凭据和密钥，启动各服务；在交互终端按提示为首个 Manager（默认 admin）设置密码。非交互运行后，在终端执行 `bash "$EJOB_HOME/current/manage.sh" manager admin` 完成首次建号。

## 检查与日常维护

```bash
bash "$EJOB_HOME/current/manage.sh" status
tail -n 80 "$EJOB_HOME/run/logs/backend.log"
# 在实际用户电脑上，用证书对应的主机名及系统信任链确认访问
curl -fsS https://10.232.82.15:8088/api/v1/auth/sso/status
```

日常启停使用 `bash "$EJOB_HOME/current/manage.sh" stop` 和 `bash "$EJOB_HOME/current/manage.sh" start`。服务器重启后由部署账号重新启动，或由 IT 托管。核对旧账号登录、原模板、执行副本和历史附件。客户证书轮换、磁盘容量与备份保留由现场维护。

## 失败处理与恢复

遇到校验或备份错误时，脚本会停止并显示原因。若尚未切换且迁移未开始，排除端口、空间、权限等问题后可启动当前旧版本或重试部署。若新程序已开始迁移，先检查后端日志；Flyway 可能已提交部分迁移。修正原因后可重跑 deploy.sh。使用数据库历史与备份排查，请保留迁移记录。若要恢复升级前的完整状态，请在维护窗口按以下步骤操作。恢复会回到备份时点，须先核对升级后的新数据。

```bash
# 选择本次升级打印的备份目录
SAVE="$EJOB_HOME/upgrade-backups/替换为实际目录名"
(cd "$SAVE" && sha256sum -c SHA256SUMS)
OLD=$(cat "$SAVE/RELEASE")
bash "$EJOB_HOME/current/manage.sh" stop
# 确认专用 PostgreSQL、Redis、Java、NGINX 均已停止，留足同时容纳两份 shared 的空间
mv -T "$EJOB_HOME/shared" "$EJOB_HOME/shared.before-restore-$(date +%Y%m%d%H%M%S)"
tar -xzf "$SAVE/shared.tar.gz" -C "$EJOB_HOME"
bash "$EJOB_HOME/current/manage.sh" use "$OLD"
bash "$EJOB_HOME/current/manage.sh" start
bash "$EJOB_HOME/current/manage.sh" status
```

此处使用同机同大版本 PostgreSQL 的停机物理备份。外置证书链接对应的原文件由 IT 保留。若采用外置表空间或外部数据库，须由 DBA 单独协调恢复。备份中含业务数据、凭据和密钥，仅限授权账号读取。
