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
    printf '\n1. 查看详细状态\n2. 查看 Telegram 连接链接\n3. 查看最近日志\n4. 重启服务\n0. 退出\n'
    read -r -p '请选择 [0–4]：' choice || exit 0
    case "$choice" in
        1) systemctl status mtg.service --no-pager -l ;;
        2) /usr/local/bin/mtg access /etc/mtg.toml ;;
        3) journalctl -u mtg.service -n 30 --no-pager ;;
        4) systemctl restart mtg.service ;;
        0) exit 0 ;;
        *) printf '请输入 0–4。\n' ;;
    esac
done
