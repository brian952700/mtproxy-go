#!/usr/bin/env bash
# Run from the repository root. Only the throwaway container touches system paths.
set -euo pipefail
cd "$(dirname "$0")"
for script in install-mtg.sh mt check.sh; do bash -n "$script"; done
shellcheck -x -S warning install-mtg.sh mt check.sh
sed -n "/<<'MT_MENU'$/,/^MT_MENU$/{ /<<'MT_MENU'$/d; /^MT_MENU$/d; p; }" install-mtg.sh | diff -u mt -
grep -Fq 'curl -fsSL https://raw.githubusercontent.com/brian952700/mtproxy-go/main/install-mtg.sh -o install-mtg.sh && bash install-mtg.sh' README.md
[[ ${1:-} == --integration ]] || exit 0

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
cp mt install-mtg.sh "$fixture/"
case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *) exit 1 ;;
esac
version=$(sed -n 's/^version=//p' install-mtg.sh)
file="mtg-$version-linux-$arch.tar.gz"
curl -fsSL --retry 3 --max-time 90 "https://github.com/9seconds/mtg/releases/download/v$version/$file" -o "$fixture/release"
docker build -t "mtg-test-$$" - <<'DOCKER'
FROM debian:12-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl jq iproute2 procps util-linux passwd
DOCKER
docker run --rm -i --network none -v "$fixture:/suite:ro" "mtg-test-$$" bash -seu -o pipefail <<'TEST' | tee "$fixture/result"
trap 'echo "Test failed on line $LINENO"; tail -n 10 /tmp/service.log 2>/dev/null || true' ERR
mkdir -p /run/systemd/system /etc/systemd/system /run/lock /usr/local/bin
cd /suite
source ./mt
valid_domain addons.mozilla.org
if valid_domain a..example.org || valid_port 65536; then exit 1; fi
# Simulated routes do not expose the container to the network.
ip() {
    case "$*" in
        "-o -6 addr show scope global") echo '2: eth0 inet6 2001:db8::7/64 scope global' ;;
        "-6 route get "*) [[ $route == yes ]] ;;
        "-4 route get "*) return 0 ;;
    esac
}
route=no; network; [[ $v6 == 0 && $has6 == 1 ]]
route=yes; network; [[ $v6 == 1 && $v4 == 1 ]]
unset -f ip
cat > /usr/local/bin/timedatectl <<'EOF'
#!/bin/bash
echo yes
EOF
cat > /usr/local/bin/curl <<'EOF'
#!/bin/bash
set -eu
while [[ $# -gt 0 ]]; do
    if [[ $1 == -o ]]; then
        if [[ $3 == *install-mtg.sh ]]; then cp /suite/install-mtg.sh "$2"
        elif [[ -e /tmp/bad-download ]]; then echo bogus > "$2"
        else cp /suite/release "$2"; fi
        exit
    fi
    shift
done
exit 1
EOF
cat > /usr/local/bin/systemctl <<'EOF'
#!/bin/bash
set -eu
unit=/etc/systemd/system/mtg.service
state=inactive
pid=0
if [[ -e /run/test.pid ]]; then pid=$(cat /run/test.pid); state=active; fi
stop() {
    if [[ $state == active ]]; then
        kill "$pid" || true
        rm /run/test.pid
        sleep 0.3
    fi
}
case "$1" in
    cat) [[ -f $unit ]] ;;
    is-active) [[ $2 == --quiet ]] || echo "$state"; [[ $state == active ]] ;;
    is-enabled|daemon-reload|reset-failed) exit 0 ;;
    show)
        case "$3" in
            FragmentPath) echo "$unit" ;;
            MainPID) echo "$pid" ;;
            DropInPaths) echo '' ;;
            ActiveState) echo "$state" ;;
            *) exit 1 ;;
        esac ;;
    disable|stop) stop ;;
    enable|start|restart)
        stop
        if [[ -e /tmp/fail-once ]]; then rm /tmp/fail-once; exit 1; fi
        setpriv --reuid mtg --regid mtg --init-groups /usr/local/bin/mtg run /etc/mtg.toml \
            > /tmp/service.log 2>&1 9>&- </dev/null &
        echo $! > /run/test.pid ;;
    *) exit 1 ;;
esac
EOF
# Show process information under the service UID even without container ptrace capability.
cat > /usr/local/bin/ss <<'EOF'
#!/bin/bash
if getent passwd mtg >/dev/null; then
    exec setpriv --reuid mtg --regid mtg --init-groups /usr/bin/ss "$@"
fi
exec /usr/bin/ss "$@"
EOF
chmod 755 /usr/local/bin/{systemctl,timedatectl,curl,ss}
run_install() { bash install-mtg.sh "$@"; }
choose() { printf '%s\n' "$@" 0 | /usr/local/bin/mt > /tmp/output; }
touch /tmp/bad-download
if run_install; then exit 1; fi
rm /tmp/bad-download
[[ ! -e $config && ! -e $binary ]]
touch /tmp/fail-once
if run_install; then exit 1; fi
[[ ! -e $config && ! -e $binary && ! -e $record ]]
echo 'PASS invalid release and failed start rollback'

# Force a failure limited to the menu, then retry without replacing credentials.
cat > /usr/local/bin/mv <<'EOF'
#!/bin/bash
if [[ ${!#} == /usr/local/bin/mt ]]; then exit 1; fi
exec /bin/mv "$@"
EOF
chmod +x /usr/local/bin/mv
if run_install; then exit 1; fi
rm /usr/local/bin/mv
listening 3128
[[ $(tls_name) == addons.mozilla.org && ! -e $menu ]]
printf '\n# local settings\npublic-ipv4 = "192.0.2.1"\npublic-ipv6 = "2001:db8::8"\n' >> "$config"
cp "$config" /tmp/original
oldpid=$(cat /run/test.pid)
run_install
cmp ./mt "$menu"
if run_install example.org 443; then exit 1; fi
cmp /tmp/original "$config"
[[ $(cat /run/test.pid) == "$oldpid" ]]
choose 1
grep -q 'tg://proxy?' /tmp/output
grep -q 'IPv6' /tmp/output
if grep -q '"secret"' /tmp/output; then exit 1; fi
echo 'PASS same version, unchanged PID, links, menu failure and recovery'

# Reconstruct both old unit templates, without a receipt or management menu.
cp "$unit" /tmp/new-unit
cp "$record" /tmp/new-record
sed -i '1d;/^StartLimit/d;/^PrivateTmp/d;/^Protect/d;s/RestartSec=4/RestartSec=3/' "$unit"
rm "$record" "$menu"
run_install
cmp /tmp/original "$config"
sed -i 's/^User=mtg/DynamicUser=yes/;s|^Group=mtg|LoadCredential=mtg.toml:/etc/mtg.toml|;s|run /etc/mtg.toml|run %d/mtg.toml|' "$unit"
rm "$record"
run_install
cmp /tmp/original "$config"
cp /tmp/new-unit "$unit"
cp /tmp/new-record "$record"
echo 'PASS static and dynamic legacy units'

# Simulate an older installed binary with a working version and a real config parser.
cp "$binary" /tmp/real
chmod 755 /tmp/real
cat >/tmp/old <<'EOF'
#!/bin/bash
if [[ $1 == --version ]]; then echo 'v2.2.0'; exit; fi
exec /tmp/real "$@"
EOF
chmod 755 /tmp/old
install -m 0755 /tmp/old "$binary"
owner=$(id -u mtg):$(id -g mtg)
save_record
touch /tmp/fail-once
if run_install; then exit 1; fi
cmp /tmp/old "$binary"
cmp /tmp/original "$config"
listening 3128
run_install
cmp /tmp/real "$binary"
cmp /tmp/original "$config"
listening 3128
echo 'PASS binary upgrade and rollback'

choose 5
run_install
[[ ! -f /run/test.pid ]]
choose 4
touch /tmp/fail-once
choose 8 33128 CHANGE
cmp /tmp/original "$config"
listening 3128
oldsecret=$(setting secret)
choose 8 33128 CHANGE
[[ $(configured_port) == 33128 && $(setting secret) == "$oldsecret" ]]
choose 9 example.org CHANGE
[[ $(tls_name) == example.org && $(setting secret) != "$oldsecret" ]]
grep -q '# local settings' "$config"
listening 33128
choose 10
choose 11
echo 'PASS inactive state, menu updates, confirmed edits and rollback'

cp "$config" "$config.bak"
touch /root/install-mtg.sh
choose 99 '' NO
[[ -f $config ]]
choose 99 '' UNINSTALL
[[ -e $config.bak && -e /root/install-mtg.sh && ! -e $config && ! -e $binary &&
    ! -e $unit && ! -e $menu && ! -e $record ]]
if getent passwd mtg || getent group mtg; then exit 1; fi
echo 'PASS uninstall cancellation, cleanup and manual backup retention'
echo 'Integration tests complete'
TEST
grep -Fxq 'Integration tests complete' "$fixture/result"
