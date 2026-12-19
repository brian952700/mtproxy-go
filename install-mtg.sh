#!/usr/bin/env bash
set -euo pipefail
umask 077

cyan='' green='' yellow='' red='' reset=''
if [[ -t 1 && ${TERM:-dumb} != dumb && ! ${NO_COLOR+x} ]]; then
    cyan=$'\033[36m' green=$'\033[32m' yellow=$'\033[33m'
    red=$'\033[31m' reset=$'\033[0m'
fi

stage() { printf '\n%s  [%s/4] %s%s\n' "$cyan" "$1" "$2" "$reset"; }
done_step() { printf '%s      完成%s\n' "$green" "$reset"; }
die() { printf '%s  失败：%s%s\n' "$red" "$*" "$reset" >&2; exit 1; }

version=2.3.0
printf '\n%s  MTProto 代理安装器 · mtg v%s%s\n' "$cyan" "$version" "$reset"
stage 1 '检查系统与依赖'

[[ "$(uname -s)" == Linux && -d /run/systemd/system ]] || die '需要使用 systemd 的 Linux。'
(( EUID == 0 )) || die '请以 root 用户运行。'
(( $# <= 2 )) || die '用法: bash install-mtg.sh [HTTPS域名] [端口]'
domain=${1:-addons.mozilla.org}
port=${2:-3128}
[[ "$domain" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && "$domain" == *.* ]] || die '请输入域名，不带 https:// 或路径。'
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || die '端口必须为 1–65535。'

[[ -r /etc/os-release ]] || die '无法识别系统版本。'
. /etc/os-release
[[ "${ID:-}" == debian && "${VERSION_ID:-}" =~ ^[0-9]+$ ]] && (( VERSION_ID >= 10 )) || die '需要 Debian 10 或更高版本。'

for command in curl tar sha256sum awk find install jq systemctl ss flock useradd userdel getent; do
    if ! command -v "$command" >/dev/null; then
        apt-get update
        apt-get install -y --no-install-recommends ca-certificates curl tar coreutils findutils mawk jq iproute2 util-linux passwd
        break
    fi
done
if [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    apt-get update
    apt-get install -y --no-install-recommends ca-certificates
fi

for command in curl tar sha256sum awk find install jq systemctl ss flock useradd userdel getent; do
    command -v "$command" >/dev/null || die "缺少命令: $command"
done

case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *) die '仅支持 Linux x86_64 和 ARM64。' ;;
esac

exec 9>/run/lock/mtg-install.lock
flock -n 9 || die '已有安装正在进行。'
binary=/usr/local/bin/mtg
config=/etc/mtg.toml
unit=/etc/systemd/system/mtg.service
menu=/usr/local/bin/mt
if [[ -e "$menu" || -L "$menu" ]]; then
    [[ -f "$menu" && ! -L "$menu" ]] && grep -Fq 'MTProto 代理管理' "$menu" || die "$menu 已被其他程序占用。"
fi

install_menu() (
    mkdir -p /usr/local/bin
    staged=$(mktemp /usr/local/bin/.mt.XXXXXXXX)
    trap 'rm -f -- "$staged"' EXIT
    cat > "$staged" <<'MT_MENU'
#!/usr/bin/env bash
set -u

if (( EUID != 0 )); then
    printf '请以 root 用户运行 mt。\n' >&2
    exit 1
fi

while true; do
    printf '\nMTProto 代理管理\n'
    printf '服务状态：'
    systemctl is-active mtg.service || true
    printf '开机启动：'
    systemctl is-enabled mtg.service 2>/dev/null || true
    printf '\n1. 查看详细状态\n2. 查看 Telegram 连接链接\n3. 查看最近日志\n4. 重启服务\n5. 完全卸载\n0. 退出\n'
    read -r -p '请选择 [0–5]：' choice || exit 0
    case "$choice" in
        1) systemctl status mtg.service --no-pager -l ;;
        2) /usr/local/bin/mtg access /etc/mtg.toml ;;
        3) journalctl -u mtg.service -n 30 --no-pager ;;
        4) systemctl restart mtg.service ;;
        5)
            printf '将删除 mtg 服务、程序、配置、密钥和管理菜单。\n'
            read -r -p '请输入 UNINSTALL 确认卸载：' confirmation || exit 0
            if [[ "$confirmation" != UNINSTALL ]]; then
                printf '已取消卸载。\n'
                continue
            fi
            (
                set -e
                if systemctl cat mtg.service >/dev/null 2>&1; then
                    systemctl disable --now mtg.service
                fi
                rm -f -- /etc/systemd/system/mtg.service /usr/local/bin/mtg \
                    /etc/mtg.toml /etc/mtg.toml.bak /root/install-mtg.sh
                systemctl daemon-reload
                systemctl reset-failed mtg.service 2>/dev/null || true
                if getent passwd mtg >/dev/null; then userdel mtg; fi
                if getent group mtg >/dev/null; then groupdel mtg; fi
                rm -f -- /usr/local/bin/mt
                printf 'mtg 已卸载。\n'
            )
            result=$?
            if (( result == 0 )); then exit 0; fi
            printf '卸载失败，退出码 %s。修复错误后可重试。\n' "$result" >&2
            ;;
        0) exit 0 ;;
        *) printf '请输入 0–5。\n' ;;
    esac
done
MT_MENU
    bash -n "$staged"
    chmod 0755 "$staged"
    mv -fT "$staged" "$menu"
    printf '  输入 mt 打开管理菜单，查看状态或完全卸载。\n'
)

if systemctl cat mtg.service >/dev/null 2>&1; then
    [[ -x "$binary" && -f "$config" && -f "$unit" ]] &&
        grep -Fxq "ExecStart=$binary run $config" "$unit" || die '已有其他 mtg 服务，无法自动接管。'
    install_menu
    exit 0
fi
for path in "$binary" "$config" "$unit"; do
    [[ ! -e "$path" && ! -L "$path" ]] || die "已有文件: $path"
done
if getent passwd mtg >/dev/null || getent group mtg >/dev/null; then
    die 'mtg 用户或组已存在。'
fi
listeners=$(ss -H -ltn "sport = :$port")
[[ -z "$listeners" ]] || die "TCP $port 已被占用。"

printf '      Debian %s / %s · TCP %s · %s\n' "$VERSION_ID" "$arch" "$port" "$domain"
if [[ "$(timedatectl show --property=NTPSynchronized --value 2>/dev/null || true)" != yes ]]; then
    printf '%s      未确认系统时钟已同步。时间偏差可能导致 Telegram 握手失败。%s\n' "$yellow" "$reset"
    printf '      先运行 timedatectl set-ntp true，然后用 timedatectl status 检查。\n'
    if (( VERSION_ID >= 11 )); then
        printf '      若提示 NTP not supported，可安装并启动时间同步服务：\n'
        printf '        apt-get update && apt-get install -y systemd-timesyncd && systemctl enable --now systemd-timesyncd\n'
    fi
fi
done_step

stage 2 '下载并校验 mtg'
archive="mtg-$version-linux-$arch.tar.gz"
checksums="mtg-$version-checksums.txt"
base="https://github.com/9seconds/mtg/releases/download/v$version"
tmp=$(mktemp -d)
installed=0
account_created=0
success=0
cleanup() {
    local status=$?
    if (( status != 0 )); then
        printf '%s  安装中止（退出码 %s）%s\n' "$red" "$status" "$reset" >&2
    fi
    if (( installed && !success )); then
        printf '%s  正在清理本次安装的服务和文件…%s\n' "$yellow" "$reset" >&2
        systemctl disable --now mtg.service >/dev/null 2>&1 || true
        rm -f -- "$binary" "$config" "$unit"
        systemctl daemon-reload || true
    fi
    if (( account_created && !success )); then
        userdel mtg || printf '  清理 mtg 服务账户失败。\n' >&2
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
cd "$tmp"
for file in "$archive" "$checksums"; do
    printf '      下载 %s\n' "$file"
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 -o "$file" "$base/$file"
done
awk -v file="$archive" '$2 == file || $2 == "*" file { print; found=1 } END { exit !found }' "$checksums" > checksum
sha256sum --check checksum
mkdir extracted
tar -xzf "$archive" -C extracted
mapfile -t executables < <(find extracted -type f -name mtg -perm /111)
(( ${#executables[@]} == 1 )) || die '发行包内应包含且仅包含一个 mtg 可执行文件。'
mtg_executable=${executables[0]}
secret=$("$mtg_executable" generate-secret --hex "$domain")
[[ "$secret" =~ ^ee[0-9a-f]+$ ]] || die '生成密钥失败。'

done_step

stage 3 '写入配置和服务'
bind="[::]:$port"
prefer_ip=prefer-ipv6
if [[ ! -s /proc/net/if_inet6 ]]; then
    bind="0.0.0.0:$port"
    prefer_ip=prefer-ipv4
    printf '%s      IPv6 不可用，改用 IPv4 监听%s\n' "$yellow" "$reset"
fi
printf 'secret = "%s"\nbind-to = "%s"\nprefer-ip = "%s"\n' "$secret" "$bind" "$prefer_ip" > config.toml
cat > mtg.service <<'UNIT'
[Unit]
Description=mtg Telegram MTProto proxy
Wants=network-online.target
After=network-online.target

[Service]
User=mtg
Group=mtg
ExecStart=/usr/local/bin/mtg run /etc/mtg.toml
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
Restart=on-failure
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
UNIT

useradd --system --user-group --no-create-home --shell /usr/sbin/nologin mtg
account_created=1
installed=1
install -m 0755 "$mtg_executable" "$binary"
install -o root -g mtg -m 0640 config.toml "$config"
install -m 0644 mtg.service "$unit"
systemctl daemon-reload
done_step

stage 4 '启动服务并检查监听'
systemctl enable --now mtg.service
for attempt in {1..20}; do
    listeners=$(ss -H -ltnp "sport = :$port")
    if [[ "$listeners" == *'"mtg",pid='* ]] && systemctl is-active --quiet mtg.service; then
        install_menu
        success=1
        break
    fi
    sleep 1
done
if (( !success )); then
    journalctl -u mtg.service -n 20 --no-pager >&2 || true
    die 'mtg 未成功监听，正在回滚安装。'
fi

done_step
printf '\n%s  安装成功 · 已启用开机自启%s\n' "$green" "$reset"
printf '  监听地址      %s\n' "$bind"
printf '  TLS 域名     %s\n\n' "$domain"
printf '  Telegram 连接链接（含代理密钥，请私下分享）\n'
if links=$("$binary" access "$config" | jq -r '
    [ ["IPv4", .ipv4.tg_url], ["IPv6", .ipv6.tg_url] ][]
    | select(.[1] | type == "string" and length > 0)
    | "    \(.[0])  \(.[1])"
') && [[ -n "$links" ]]; then
    printf '%s\n\n' "$links"
else
    printf '%s    暂未检测到可用的公网连接链接%s\n' "$yellow" "$reset"
    printf '    手动生成：%s access %s\n\n' "$binary" "$config"
fi
printf '  查看服务状态\n    systemctl status mtg --no-pager\n\n'
