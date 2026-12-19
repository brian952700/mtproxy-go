#!/usr/bin/env bash
# mtproxy-go: installer v2
set -euo pipefail
umask 077
version=2.3.0
menu_source() {
    cat <<'MT_MENU'
#!/usr/bin/env bash
# mtproxy-go: managed menu v2
# Shared routines are also loaded by the single-file installer.
set -uo pipefail
umask 077
binary=/usr/local/bin/mtg
config=/etc/mtg.toml
unit=/etc/systemd/system/mtg.service
menu=/usr/local/bin/mt
record=/var/lib/mtproxy-go/owner
service=mtg.service
source_url=https://raw.githubusercontent.com/brian952700/mtproxy-go/main/install-mtg.sh

cyan='' green='' yellow='' red='' reset=''
if [[ -t 1 && ${TERM:-dumb} != dumb && ! ${NO_COLOR+x} ]]; then
    cyan=$'\033[36m' green=$'\033[32m' yellow=$'\033[33m' red=$'\033[31m' reset=$'\033[0m'
fi
title() { printf '\n%s  ━━ %s ━━%s\n\n' "$cyan" "$*" "$reset"; }
ok()    { printf '    %s✓%s  %s\n' "$green" "$reset" "$*"; }
warn()  { printf '    %s!  %s%s\n' "$yellow" "$*" "$reset" >&2; }
die()   { printf '    %s✗  %s%s\n' "$red" "$*" "$reset" >&2; exit 1; }
lock() {
    [[ ! -L /run/lock/mtg-install.lock ]] || die '安装锁异常。'
    exec 9>>/run/lock/mtg-install.lock
    flock -n 9 || die '另一项安装或管理操作正在进行，请稍后再试。'
}
download() {
    curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 8 \
        --max-time 75 --retry 3 --retry-max-time 150 -o "$2" "$1"
}
valid_port() { [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }
valid_domain() {
    local name=$1 label
    local -a labels
    [[ ${#name} -le 253 && $name =~ ^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,63}$ ]] || return 1
    IFS=. read -r -a labels <<<"$name"
    for label in "${labels[@]}"; do
        [[ $label =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] || return 1
    done
}
# Read only simple top-level strings produced by this installer. Never source TOML.
setting() {
    awk -v key="$1" '
        /^[[:space:]]*\[/ { exit }
        $0 ~ "^[[:space:]]*" key "[[:space:]]*=[[:space:]]*\"[^\"]*\"[[:space:]]*(#.*)?$" {
            split($0, a, "\""); print a[2]; exit
        }' "$config"
}
configured_port() {
    local bind
    bind=$(setting bind-to) || return 1
    valid_port "${bind##*:}" || return 1
    printf '%s\n' "${bind##*:}"
}
tls_name() {
    local value host='' h c
    value=$(setting secret) || return 1
    [[ $value =~ ^ee[[:xdigit:]]{32}([[:xdigit:]]{2}){1,253}$ ]] || return 1
    h=${value:34}
    while [[ -n $h ]]; do
        printf -v c '%b' "\\x${h:0:2}"
        host+=$c
        h=${h:2}
    done
    valid_domain "$host" || return 1
    printf '%s\n' "$host"
}
version_of() {
    local v
    v=$(timeout 5 "$1" --version 2>/dev/null) || return 1
    [[ $v =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}
clock_ok() { [[ $(timedatectl show -p NTPSynchronized --value 2>/dev/null) == yes ]]; }
ipv6_stack() { [[ -r /proc/net/if_inet6 ]] && grep -q . /proc/net/if_inet6; }
network() {
    v4=0 v6=0 has6=0
    if ip -4 route get 1.1.1.1 >/dev/null 2>&1; then v4=1; fi
    if ip -o -6 addr show scope global 2>/dev/null |
        awk '$4 ~ /^[23]/ && !/tentative|dadfailed|deprecated/ { found=1 } END {exit !found}'; then
        has6=1
        if ip -6 route get 2606:4700:4700::1111 >/dev/null 2>&1; then v6=1; fi
    fi
    case "$v4$v6" in
        11) net_text='双栈路由 IPv4 + IPv6' ;;
        01) net_text='仅 IPv6 路由' ;;
        10) net_text='IPv4 路由' ;;
        *)  net_text='未检测到公网路由' ;;
    esac
    if (( !v6 )); then
        if (( has6 )); then net_text+=' · IPv6 缺少路由'
        elif ipv6_stack; then net_text+=' · IPv6 无公网地址'
        else net_text+=' · IPv6 未启用'; fi
    fi
}
outbound() {
    curl "-$1" --proto '=https' -fsS --connect-timeout 3 --max-time 5 \
        -o /dev/null https://telegram.org/ 2>/dev/null
}
show_links() {
    local links
    if links=$(timeout 12 "$binary" access "$config" 2>/dev/null | jq -r '
        [["IPv4", .ipv4.tg_url], ["IPv6", .ipv6.tg_url]][]
        | select(.[1] | type=="string" and startswith("tg://proxy?"))
        | "    \(.[0])\n    \(.[1])\n"') && [[ -n $links ]]; then
        title 'Telegram 连接链接'
        printf '%s\n\n' "$links"
        warn '链接内含代理密钥，请私下保存。公网入站请在客户端验证。'
    else
        warn '没有取得公网链接。请稍后在 mt 中选择 1 重试，或选择 7 诊断。'
    fi
}
active() { systemctl is-active --quiet "$service"; }
listening() {
    local sockets
    listener_pid=$(systemctl show -p MainPID --value "$service") || return 1
    [[ $listener_pid =~ ^[1-9][0-9]*$ ]] || return 1
    sockets=$(ss -H -ltnp "sport = :$1") || return 1
    [[ $sockets == *"pid=$listener_pid,"* ]] && active
}
wait_ready() {
    local previous='' i
    for (( i=0; i<25; i++ )); do
        if listening "$1"; then
            if [[ $listener_pid == "$previous" ]]; then return 0; fi
            previous=$listener_pid
        else
            previous=''
        fi
        sleep 1
    done
    warn '未确认服务持续监听，请用 journalctl -u mtg -n 30 检查原因。'
    return 1
}
free_port() {
    local sockets
    sockets=$(ss -H -ltn "sport = :$1") || die '无法读取监听端口。'
    [[ -z $sockets ]] || die "TCP $1 已被占用。"
}

file_hash() { sha256sum -- "$1" | awk '{print $1}'; }
plain_file() { [[ -f $1 && ! -L $1 && $(stat -c %u "$1") == 0 ]]; }
menu_owned() {
    plain_file "$menu" &&
        grep -Fxq '# mtproxy-go: managed menu v2' "$menu"
}
# Recognize both historical units. Unknown files and overrides require manual review.
inspect_install() {
    local f digest overrides
    [[ ! -L ${record%/*} ]] || die '安装记录路径异常。'
    for f in "$unit" "$config" "$binary"; do
        plain_file "$f" || die "缺失、链接或非 root 文件，保留原状：$f"
    done
    overrides=$(systemctl show -p DropInPaths --value "$service") || die '无法检查服务覆盖配置。'
    [[ -x $binary && $(systemctl show -p FragmentPath --value "$service") == "$unit" &&
       -z $overrides ]] ||
        die '检测到其他服务定义或覆盖配置，已停止自动操作。'
    digest=$(file_hash "$unit")
    case "$digest" in
        82d140e824a8a00529a29dc6aa270b9b72bb1f18cbd39b4b0677450cef5c0216)
            owner=$(awk -F: '$1=="mtg" && $7=="/usr/sbin/nologin" && $3>0 && $4>0 {print $3 ":" $4}' /etc/passwd)
            [[ -n $owner && $(getent group mtg | cut -d: -f3) == "${owner#*:}" ]] ||
                die 'mtg 服务账户不符合安装记录。' ;;
        f8bdc7c2b5ec38a34b33609e95480b58203734f97c8e2864663f8bb693677cae)
            owner=dynamic ;;
        *) grep -Fxq '# mtproxy-go: service v2' "$unit" && plain_file "$record" ||
               die '不认识此 mtg 服务，已保留原文件。'
           owner=$(id -u mtg):$(id -g mtg) ;;
    esac
    if [[ $owner != dynamic ]]; then
        [[ $(getent group mtg | cut -d: -f3) == "${owner#*:}" && $(getent passwd mtg | cut -d: -f3,4) == "$owner" ]] ||
            die '服务账户或组已被变更，已停止自动操作。'
    fi
    if [[ -e $record || -L $record ]]; then
        plain_file "$record" && [[ $(cat "$record") == "$digest $(file_hash "$binary") $owner" ]] ||
            die '安装记录与现有文件或账户不符，请人工核对。'
    fi
}
save_record() (
    local stage unit_hash bin_hash
    unit_hash=$(file_hash "$unit")
    bin_hash=$(file_hash "$binary")
    if [[ ! -d ${record%/*} ]]; then install -d -m 0700 "${record%/*}"; fi
    [[ ! -L ${record%/*} && $(stat -c '%u:%a' "${record%/*}") == 0:700 ]] ||
        die '安装记录目录应由 root 管理且权限为 0700。'
    stage=$(mktemp "$record.XXXXXXXX")
    trap 'rm -f -- "$stage"' EXIT
    printf '%s %s %s\n' "$unit_hash" "$bin_hash" "$owner" > "$stage"
    mv -fT -- "$stage" "$record"
)
validate_config() {
    # Explicit addresses keep the parser check local, even on offline machines.
    timeout 10 "$1" access --ipv4 127.0.0.1 --ipv6 ::1 "$2" >/dev/null 2>&1 ||
        die 'mtg 无法读取配置，原文件未替换。'
}
# Atomic replacement on the destination filesystem. Traps are scoped to this subshell.
replace_file() (
    local target=$1 candidate=$2 port=$3 dir state swapped=0
    state=$(systemctl show -p ActiveState --value "$service")
    case "$state" in active|inactive|failed) ;; *) die '服务状态正在变化，请稍后重试。';; esac
    dir=$(mktemp -d "${target%/*}/.mtg-update.XXXXXXXX")
    finish_swap() {
        local rc=$?
        trap - EXIT INT TERM HUP
        if (( swapped && rc != 0 )); then
            warn '更新未通过检查，正在恢复原文件。'
            mv -fT -- "$dir/previous" "$target" || die "自动恢复失败，原文件保留在 $dir/previous"
            if [[ $state == active ]]; then
                systemctl restart "$service" && wait_ready "$(configured_port)" ||
                    warn '文件已恢复，请检查服务状态。'
            fi
        fi
        rm -rf -- "$dir"
        exit "$rc"
    }
    trap finish_swap EXIT
    trap 'exit 130' INT TERM HUP
    cp -p -- "$target" "$dir/previous"
    if [[ $target == "$config" ]]; then
        cp -p -- "$config" "$dir/next"
        cat "$candidate" > "$dir/next"
        validate_config "$binary" "$dir/next"
    else
        install -m 0755 "$candidate" "$dir/next"
        validate_config "$dir/next" "$config"
    fi
    cmp -s "$target" "$dir/previous" || die '文件在更新期间被修改，请重试。'
    swapped=1
    mv -fT -- "$dir/next" "$target"
    if [[ $state == active ]]; then
        systemctl restart "$service"
        wait_ready "$port"
    fi
    if [[ $target == "$binary" ]]; then save_record; fi
    swapped=0
)
change_setting() (
    local key value port bind dir answer hostname
    port=$(configured_port) || die '请手动检查配置中的 bind-to。'
    if [[ $1 == port ]]; then
        read -r -p "  新端口（当前 $port，回车取消）  " value || exit 0
        [[ -n $value && $value != "$port" ]] || exit 0
        valid_port "$value" || die '端口须在 1–65535 之间。'
        free_port "$value"
        port=$value
        bind=$(setting bind-to)
        [[ $bind =~ ^(\[[0-9a-fA-F:.]+\]|[0-9.]+):[0-9]+$ ]] || die '不支持自动修改此监听地址。'
        value="${bind%:*}:$port"
        key='bind-to'
        warn "请确保防火墙放行 TCP $port。更改后需重新导入链接。"
    else
        read -r -p '  新 Fake TLS 域名（回车取消）  ' hostname || exit 0
        [[ -n $hostname ]] || exit 0
        valid_domain "$hostname" || die '请填写有效的 ASCII 域名，不带协议、端口或路径。'
        [[ $hostname != "$(tls_name || true)" ]] || exit 0
        [[ $(setting secret) =~ ^ee[[:xdigit:]]+$ ]] || die '仅支持安装器创建的十六进制 Fake TLS 密钥。'
        key=secret
        warn '修改域名会生成新密钥，所有旧链接都会失效。'
    fi
    read -r -p '  输入 CHANGE 确认修改  ' answer || exit 0
    [[ $answer == CHANGE ]] || exit 0
    if [[ $key == secret ]]; then
        value=$("$binary" generate-secret --hex "$hostname")
        [[ $value =~ ^ee[0-9a-f]+$ ]] || die '生成密钥失败。'
    fi
    dir=$(mktemp -d)
    trap 'rm -rf -- "$dir"' EXIT
    # Pass the new value through a pipe, keeping secrets out of process arguments.
    printf '%s\n' "$value" | awk -v key="$key" '
        NR==FNR { v=$0; next }
        /^[[:space:]]*\[/ { section=1 }
        !section && $0 ~ "^[[:space:]]*" key "[[:space:]]*=" {
            if (!sub(/"[^"]*"/, "\"" v "\"")) exit 1
            changed++
        }
        { print }
        END { if (changed != 1) exit 1 }' - "$config" > "$dir/config"
    replace_file "$config" "$dir/config" "$port"
    ok '配置已更新，服务启停状态已保留。'
    show_links
)

diagnose() {
    local port family host
    title '网络与故障诊断'
    port=$(configured_port) || die '无法识别监听端口。'
    listening "$port" && ok "主进程正在监听 TCP $port" || warn '服务未运行或端口与配置不符。'
    clock_ok && ok '系统时钟已同步' || warn '未确认时钟同步，时差可能导致握手被拒绝。'
    network
    printf '    本机网络  %s\n' "$net_text"
    for family in 4 6; do
        if [[ $family == 4 ]]; then host=127.0.0.1; else host=::1; fi
        if timeout 2 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" 2>/dev/null; then
            ok "IPv$family 回环 TCP 可连接"
        else
            warn "IPv$family 回环未连通，请核对监听地址。"
        fi
        if outbound "$family"; then ok "IPv$family 可访问 telegram.org"
        else warn "IPv$family 访问 telegram.org 未成功"; fi
    done
    title 'mtg doctor · 时差、数据中心与 TLS'
    timeout 40 "$binary" doctor "$config" 2>&1 |
        awk '/^Validate SNI-DNS/ {sni=1} sni && /❌/ {warn=1; next} {print}
             END {if (warn) print "  ! SNI 与公网地址未匹配。使用第三方域名时常见，需结合其他结果判断。"}' ||
        warn '诊断超时或未完成。'
    warn '本机检查无法验证外网入站，请从客户端测试并核对防火墙与安全组。'
}
uninstall() {
    local answer backup=no
    plain_file "$record" && menu_owned || die '未识别到本脚本的完整安装记录。'
    warn '将停止并移除 mtg 服务、程序、配置、密钥、管理菜单和安装记录。'
    if [[ $owner != dynamic ]]; then
        [[ $(getent passwd mtg | cut -d: -f7) == /usr/sbin/nologin &&
           $(getent group mtg | cut -d: -f4) == '' ]] || die '服务账户或组已被其他用途占用，请人工核对。'
        if awk -F: -v gid="${owner#*:}" '$4==gid && $1!="mtg" {used=1} END {exit !used}' /etc/passwd; then
            die '另有账户将 mtg 设为主组，已取消卸载。'
        fi
        warn "同时清理记录中的 mtg 专用账户与组（$owner）。"
    fi
    if plain_file "$config.bak"; then
        read -r -p "  另有 $config.bak，输入 DELETE-BACKUP 才删除，回车保留  " answer || return 0
        if [[ $answer == DELETE-BACKUP ]]; then backup=yes; fi
    fi
    read -r -p '  输入 UNINSTALL 确认完全卸载  ' answer || return 0
    if [[ $answer != UNINSTALL ]]; then printf '  已取消卸载。\n'; return 0; fi
    inspect_install
    systemctl disable --now "$service"
    [[ $(systemctl show -p ActiveState --value "$service") == inactive ]] ||
        die '未确认服务已停止，文件已保留。'
    if [[ $owner != dynamic ]]; then
        userdel mtg
        if getent group mtg >/dev/null; then groupdel mtg; fi
    fi
    rm -f -- "$unit" "$binary" "$config"
    if [[ $backup == yes ]]; then rm -f -- "$config.bak"; fi
    systemctl daemon-reload
    systemctl reset-failed "$service" 2>/dev/null || true
    rm -f -- "$menu" "$record"
    rmdir "${record%/*}" 2>/dev/null || true
    ok '已卸载。保留下载的安装脚本、共享依赖和时间服务。'
}
update_from_repo() (
    local dir
    dir=$(mktemp -d)
    trap 'rm -rf -- "$dir"' EXIT
    download "$source_url" "$dir/install.sh"
    bash -n "$dir/install.sh"
    grep -Fxq '# mtproxy-go: installer v2' "$dir/install.sh" || die '下载的版本不支持安全升级。'
    bash "$dir/install.sh" "$1"
)
dashboard() {
    local state enabled pid seconds=0 kb=0 age='—' memory='—' clock='未确认' ver
    state=$(systemctl is-active "$service" 2>/dev/null || true)
    case "$state" in
        active) state="${green}运行中${reset}" ;;
        inactive) state='已停止' ;;
        failed) state="${red}启动失败${reset}" ;;
        *) state="${yellow}${state:-未知}${reset}" ;;
    esac
    if systemctl is-enabled --quiet "$service" 2>/dev/null; then enabled=已开启; else enabled=未开启; fi
    pid=$(systemctl show -p MainPID --value "$service" 2>/dev/null || true)
    if [[ $pid =~ ^[1-9][0-9]*$ && -r /proc/$pid/stat ]]; then
        seconds=$(awk -v hz="$(getconf CLK_TCK)" 'NR==1 {u=$1; next} {print int(u-$22/hz)}' /proc/uptime "/proc/$pid/stat" 2>/dev/null || true)
        if [[ $seconds =~ ^[0-9]+$ ]]; then
            age="$((seconds/86400)) 天 $((seconds/3600%24)) 时 $((seconds/60%60)) 分"
        fi
        kb=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status" 2>/dev/null || true)
        if [[ $kb =~ ^[0-9]+$ ]]; then memory="$((kb/1024)) MiB"; fi
    fi
    ver=$(version_of "$binary" || printf '未知')
    clock_ok && clock=已同步
    network
    title "MTProto 代理管理 · mtg $ver"
    printf '    服务状态    %s    自启 %s\n' "$state" "$enabled"
    printf '    运行时间    %s    内存 %s\n' "$age" "$memory"
    printf '    监听配置    %s\n' "$(setting bind-to)"
    printf '    Fake TLS    %s\n' "$(tls_name || printf '自定义')"
    printf '    本机网络    %s\n    时钟同步    %s\n\n' "$net_text" "$clock"
    printf '     1  连接链接       2  详细状态       3  最近日志\n'
    printf '     4  启动服务       5  停止服务       6  重启服务\n'
    printf '     7  故障诊断       8  修改端口       9  修改域名\n'
    printf '    10  更新程序      11  更新菜单\n\n'
    printf '    %s99  完全卸载%s       0  退出\n\n' "$red" "$reset"
}
action() {
    local op port
    case "$1" in
        1) show_links ;;
        2) systemctl status "$service" --no-pager -l || true ;;
        3) journalctl -u "$service" -n 30 --no-pager ;;
        7) diagnose ;;
        10) update_from_repo --program-only ;;
        11) update_from_repo --menu-only ;;
        4|5|6|8|9|99)
            lock
            inspect_install
            case "$1" in
                4|6)
                    if [[ $1 == 4 ]]; then op=start; else op=restart; fi
                    port=$(configured_port)
                    systemctl "$op" "$service"
                    wait_ready "$port"
                    ok "服务正在监听 TCP $port" ;;
                5) systemctl stop "$service"; ok '服务已停止。' ;;
                8) change_setting port ;;
                9) change_setting domain ;;
                99) uninstall ;;
            esac ;;
        *) warn '请输入 0–11 或 99。' ;;
    esac
}
main_menu() {
    local choice result
    (( EUID == 0 )) || die '请以 root 用户运行 mt。'
    set +e
    while true; do
        dashboard
        read -r -p '  请选择  ' choice || break
        [[ $choice != 0 ]] || break
        ( set -e; action "$choice" )
        result=$?
        if (( result )); then warn "操作未完成，退出码 $result。"
        elif [[ $choice == 99 && ! -e $menu ]]; then break
        elif [[ $choice == 11 && -x $menu ]]; then exec "$menu"; fi
    done
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main_menu; fi
MT_MENU
}

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
menu_source > "$tmp/mt"
bash -n "$tmp/mt"
# shellcheck source=mt
source "$tmp/mt"

stage() { title "[$1/5] $2"; }
mode=auto
case ${1:-} in
    --menu-only) mode=menu; shift ;;
    --program-only) mode=program; shift ;;
esac
(( EUID == 0 )) || die '请以 root 用户运行。'
[[ $(uname -s) == Linux && -d /run/systemd/system ]] || die '需要使用 systemd 的 Linux。'
[[ -r /etc/os-release ]] || die '无法识别系统版本。'
# shellcheck source=/dev/null
source /etc/os-release
[[ ${ID:-} == debian && ${VERSION_ID:-} =~ ^[0-9]+$ ]] && (( VERSION_ID >= 10 )) ||
    die '需要 Debian 10 或更高版本。'
case "$(uname -m)" in
    x86_64) arch=amd64; digest=11c038ea5eeebd5d49148048975c24f7b0c4fa4c1cf4f15a2410203e2da01812 ;;
    aarch64) arch=arm64; digest=86e0fc6f50bfb453b7a6e8b91497c6661a7d64a3f607828e0e42f534d795ac5a ;;
    *) die '仅支持 AMD64 和 ARM64。' ;;
esac
(( $# <= 2 )) || die '用法: bash install-mtg.sh [HTTPS域名] [端口]'
domain=${1:-addons.mozilla.org}
port=${2:-3128}
title 'MTProto · 安装与升级'
stage 1 '检查环境'
ok "Debian $VERSION_ID · $arch · root"
command -v flock >/dev/null || die '需要 Debian 基础包 util-linux（flock）。'
lock
[[ ! -L ${record%/*} && ! -L $record ]] || die '拒绝使用链接形式的安装记录。'
existing=0
if systemctl cat "$service" >/dev/null 2>&1; then
    existing=1
    inspect_install
    (( $# == 0 )) || die '已有配置，未作更改。请去掉参数升级，或用 mt 选 8 / 9 修改端口或域名。'
    ok '检测到已有服务，将原样保留配置、密钥和开机启动设置。'
else
    [[ $mode == auto ]] || die '没有找到已有的 mtg 服务。'
    for path in "$binary" "$config" "$unit" "${record%/*}"; do
        [[ ! -e $path && ! -L $path ]] || die "发现已有文件，未覆盖：$path"
    done
    if getent passwd mtg >/dev/null || getent group mtg >/dev/null; then die '已存在同名用户或组。'; fi
    valid_domain "$domain" || die '需要有效的 ASCII 域名，不带协议、端口或路径。'
    valid_port "$port" || die '端口须在 1–65535 之间。'
    ok "Fake TLS · $domain · TCP $port"
fi

menu_available() {
    if [[ ! -e $menu && ! -L $menu ]]; then return 0; fi
    if menu_owned; then return 0; fi
    if (( existing )) && plain_file "$menu"; then
        case "$(file_hash "$menu")" in
            516c677193baacf88cd2635081011a1ede843a54ff0248f876e97a2416e4aa59|b61ea9b6cf4d3dcc7c141bf585a1d9b783ee8070686624d225be5fb5c3a917e8) return 0 ;;
        esac
    fi
    return 1
}
if [[ $mode != program ]]; then
    menu_available || die "$menu 由其他程序使用，未覆盖。"
fi
install_menu() (
    local staged
    staged=$(mktemp /usr/local/bin/.mt.XXXXXXXX) || exit 1
    trap 'rm -f -- "$staged"' EXIT
    install -m 0755 "$tmp/mt" "$staged" || exit 1
    menu_available || exit 1
    mv -fT -- "$staged" "$menu" || exit 1
)
refresh_menu() {
    if install_menu; then
        ok '管理菜单已就绪，输入 mt 打开。'
    else
        warn '菜单写入失败，代理和密钥已保留。修复后重跑原安装命令即可。'
        return 1
    fi
}

stage 2 '依赖与时间同步'
packages=()
need() {
    local package=$1 cmd
    shift
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null; then packages+=("$package"); return; fi
    done
}
need curl curl
need tar tar
need gzip gzip
need jq jq
need iproute2 ip ss
need passwd useradd userdel groupdel
need mawk awk
need coreutils sha256sum timeout install
need diffutils cmp
if [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then packages+=(ca-certificates); fi
apt_updated=0
add_packages() {
    if (( !apt_updated )); then
        apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=15 update || return 1
        apt_updated=1
    fi
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=15 \
        install --no-remove --no-install-recommends -y "$@"
}
if (( ${#packages[@]} )); then
    add_packages "${packages[@]}" || die '依赖安装失败。请检查网络、系统时间和 Debian 软件源。'
fi
for cmd in curl tar gzip sha256sum timeout awk install jq ss ip useradd userdel groupdel cmp; do
    command -v "$cmd" >/dev/null || die "缺少命令 $cmd。"
done
ok '依赖已满足'
ensure_clock() {
    local daemon found='' i
    if clock_ok; then ok '时钟已同步'; return; fi
    if (( !existing )); then
        for daemon in chrony chronyd ntp ntpsec openntpd systemd-timesyncd; do
            if systemctl is-active --quiet "$daemon.service"; then found=$daemon; break; fi
            if [[ -z $found ]] && systemctl cat "$daemon.service" >/dev/null 2>&1; then found=$daemon; fi
        done
        if [[ -z $found ]] && (( VERSION_ID >= 11 )); then
            if add_packages systemd-timesyncd; then found=systemd-timesyncd; fi
        fi
        if [[ $found == systemd-timesyncd ]] && ! systemctl is-active --quiet systemd-timesyncd.service; then
            systemctl enable --now systemd-timesyncd.service || warn '无法启动 systemd-timesyncd。'
        elif [[ -z $found ]] && (( VERSION_ID == 10 )); then
            timedatectl set-ntp true || warn '请检查 Debian 10 自带的时间同步服务。'
        fi
        for (( i=0; i<8; i++ )); do
            if clock_ok; then ok '时钟已同步'; return; fi
            sleep 1
        done
    fi
    warn '未确认时钟同步，时间偏差会导致握手失败。请运行 timedatectl status 和 mt 选项 7。'
}
ensure_clock
network
printf '    本机网络  %s\n' "$net_text"

fetch_release() {
    local file="mtg-$version-linux-$arch.tar.gz"
    download "https://github.com/9seconds/mtg/releases/download/v$version/$file" "$tmp/$file" ||
        die '下载超时或失败，未替换现有程序。'
    (cd "$tmp" && printf '%s  %s\n' "$digest" "$file" | sha256sum --check --status) ||
        die '发行包 SHA256 不匹配，已停止。'
    tar --no-same-owner -xzf "$tmp/$file" -C "$tmp" "${file%.tar.gz}/mtg"
    candidate="$tmp/${file%.tar.gz}/mtg"
    [[ -x $candidate && $(version_of "$candidate") == "$version" ]] || die '发行包版本或可执行文件异常。'
    ok "mtg v$version · SHA256 校验通过"
}
if (( existing )); then
    stage 3 '检查已有版本'
    if [[ ! -e $record ]]; then save_record; fi
    current=$(version_of "$binary" || true)
    if [[ $mode == menu ]]; then
        ok '只更新管理菜单'
    elif [[ -z $current ]]; then
        warn '无法识别当前版本，为保护现有安装，跳过程序替换。'
        if [[ $mode == program ]]; then exit 1; fi
    elif dpkg --compare-versions "$current" lt "$version"; then
        port=$(configured_port) || die '无法识别原端口，已保留现有安装。'
        fetch_release
        replace_file "$binary" "$candidate" "$port"
        ok "已从 v$current 升级至 v$version"
    else
        ok "当前 v$current · 无需替换或重启"
    fi
    stage 4 '保留配置与密钥'
    if [[ $mode != program ]]; then refresh_menu; fi
    stage 5 '检查运行状态'
    if active; then
        if port=$(configured_port) && listening "$port"; then ok "服务正在监听 TCP $port"
        else warn '服务运行中，未确认配置端口的监听状态。请用 mt 选项 7 诊断。'; fi
    else
        warn '服务当前未运行，已保留原状态。'
    fi
    ok '升级检查完成，原配置和密钥未改写。'
    exit 0
fi

free_port "$port"
stage 3 '下载与校验'
fetch_release
stage 4 '创建配置与服务'
bind="0.0.0.0:$port"
if ipv6_stack; then bind="[::]:$port"; fi
prefer_ip='prefer-ipv4'
if (( v6 )); then
    if outbound 6; then prefer_ip='prefer-ipv6'; ok 'IPv6 HTTPS 出站正常'
    else warn 'IPv6 HTTPS 检测失败，优先 IPv4，仍允许 IPv6。'; fi
fi
secret=$("$candidate" generate-secret --hex "$domain")
[[ $secret =~ ^ee[0-9a-f]+$ ]] || die '生成代理密钥失败。'
printf 'secret = "%s"\nbind-to = "%s"\nprefer-ip = "%s"\n' "$secret" "$bind" "$prefer_ip" > "$tmp/config"
unset secret
validate_config "$candidate" "$tmp/config"
cat > "$tmp/unit" <<'UNIT'
# mtproxy-go: service v2
[Unit]
Description=mtg Telegram MTProto proxy
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=8

[Service]
User=mtg
Group=mtg
ExecStart=/usr/local/bin/mtg run /etc/mtg.toml
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
Restart=on-failure
RestartSec=4
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
UNIT

# This transaction is exclusively for a new install. It ends BEFORE menu installation.
install_service() (
    local account=0 ready=0 owner
    rollback() {
        local rc=$?
        trap - EXIT INT TERM HUP
        if (( account && !ready )); then
            warn '服务未就绪，正在回滚本次新安装。'
            if [[ -f $unit ]]; then
                systemctl disable --now "$service" >/dev/null 2>&1 || true
                if active; then die '服务仍在运行，已保留文件。'; fi
            fi
            rm -f -- "$unit" "$config" "$binary" "$record"
            rmdir "${record%/*}" 2>/dev/null || true
            systemctl daemon-reload || true
            userdel mtg || warn '清理账户失败。'
            if getent group mtg >/dev/null; then groupdel mtg || warn '清理组失败。'; fi
        fi
        exit "$rc"
    }
    trap rollback EXIT
    trap 'exit 130' INT TERM HUP
    useradd --system --user-group --no-create-home --shell /usr/sbin/nologin mtg
    account=1
    owner=$(id -u mtg):$(id -g mtg)
    install -D -m 0755 "$candidate" "$binary"
    install -o root -g mtg -m 0640 "$tmp/config" "$config"
    install -m 0644 "$tmp/unit" "$unit"
    save_record
    systemctl daemon-reload
    ok '独立服务账户、配置与安装记录已创建'
    stage 5 '启动与检查'
    systemctl enable --now "$service"
    wait_ready "$port"
    ready=1
)
install_service
ok "服务已启动 · TCP $port · 开机自启"
menu_status=0
refresh_menu || menu_status=$?
title "安装完成 · mtg v$version"
printf '    监听配置    %s\n    Fake TLS    %s\n    出站偏好    %s\n' "$bind" "$domain" "$prefer_ip"
show_links
if ! clock_ok; then warn '系统时间仍未确认同步，连接异常请先检查时钟。'; fi
exit "$menu_status"
