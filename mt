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
