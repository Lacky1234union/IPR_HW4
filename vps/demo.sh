#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
primary=${1:?Укажите SSH-алиас первого VPS}
secondary=${2:?Укажите SSH-алиас второго VPS}
name="ipr-hw4-vps-$(date +%s)-$$"
remote="/run/$name"
tunnels=()
hosts=()
cloudflare_log=

connect() {
    ssh -o BatchMode=yes -o ConnectTimeout=5 "$@"
}

cleanup() {
    for tunnel in "${tunnels[@]}"; do kill "$tunnel" 2>/dev/null || true; done
    if [[ -n $cloudflare_log ]]; then rm -f "$cloudflare_log"; fi
    if (("${#hosts[@]}" > 0)); then
        connect "$primary" "docker rm -f '$name' >/dev/null 2>&1 || true" || true
    fi
    for host in "${hosts[@]}"; do
        connect "$host" "systemctl stop '$name' 2>/dev/null || true; rm -f '$remote/web.py' '$remote/metadata.py' '$remote/haproxy.cfg'; rmdir '$remote'" || true
    done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for host in "$primary" "$secondary"; do
    connect "$host" 'command -v python3 >/dev/null && command -v systemd-run >/dev/null'
    connect "$host" 'test -z "$(ss -ltnH "( sport >= :28480 and sport <= :28483 )")"'
    connect "$host" "mkdir -m 755 '$remote'"
    hosts+=("$host")
    sed -e 's/"0.0.0.0", 8080/"127.0.0.1", 28481/' \
        -e 's/socket.gethostname()/os.environ["DEMO_BACKEND"]/' app/web.py |
        connect "$host" "cat > '$remote/web.py'"
    connect "$host" "cat > '$remote/metadata.py'" < app/metadata.py
done

connect "$primary" "systemd-run --quiet --unit='$name' --property=DynamicUser=yes --setenv=DEMO_BACKEND=vps-1 /usr/bin/python3 '$remote/web.py'"
connect "$secondary" "systemd-run --quiet --unit='$name' --property=DynamicUser=yes --setenv=DEMO_BACKEND=vps-2 /usr/bin/python3 '$remote/web.py'"

ssh -o BatchMode=yes -o ConnectTimeout=5 -o ExitOnForwardFailure=yes -N -L 127.0.0.1:38482:127.0.0.1:28481 "$secondary" &
tunnels+=("$!")
ssh -o BatchMode=yes -o ConnectTimeout=5 -o ExitOnForwardFailure=yes -N -R 127.0.0.1:28482:127.0.0.1:38482 "$primary" &
tunnels+=("$!")

image=haproxy@sha256:f57d0d97e37be7c1bcf031663f64afab16dbb1dcd55f76085451c3904d8e5bc4
connect "$primary" "cat > '$remote/haproxy.cfg'" < vps/haproxy.cfg
connect "$primary" "docker run --rm -d --name '$name' --network host -v '$remote/haproxy.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro' '$image'" >/dev/null

primary_ip=$(ssh -G "$primary" 2>/dev/null | awk '$1 == "hostname" {print $2; exit}')
secondary_ip=$(ssh -G "$secondary" 2>/dev/null | awk '$1 == "hostname" {print $2; exit}')
url="http://$primary_ip:28480"
access="внешнему адресу HAProxy"
resolve=()
curl_demo() { curl --noproxy '*' -fsS --connect-timeout 2 --max-time 6 "${resolve[@]}" "$url/"; }
stats() {
    connect "$primary" 'curl -fsS "http://127.0.0.1:28483/stats;csv"' |
        awk -F, '$1 == "web" && $2 ~ /^vps-/ {print $2, $18}'
}
await_states() {
    for ((attempt = 0; attempt < 30; attempt++)); do
        local state
        state=$(stats)
        if [[ $state == "$1" ]]; then printf '%s\n' "$state"; return; fi
        sleep 1
    done
    printf '%s\n' "$state" >&2
    return 1
}
samples() {
    for ((i = 0; i < 12; i++)); do curl_demo || return; done
}
probe_direct() {
    local source=$1 target=$2 status=0
    connect "$source" "curl --noproxy '*' -fsS --connect-timeout 3 --max-time 4 http://$target:28481/" >/dev/null 2>&1 || status=$?
    echo "$source → внешний адрес другого VPS на TCP/28481: curl exit=$status"
    [[ $status == 7 || $status == 28 ]]
}

date -u +%FT%TZ
echo "Слушающие сокеты backend"
for host in "$primary" "$secondary"; do
    printf '%s ' "$host"
    connect "$host" 'ss -ltnH "( sport = :28481 )"'
done
echo "Состояние HAProxy до сбоя"
await_states $'vps-1 UP\nvps-2 UP'
if [[ ${HW4_PUBLIC:-0} == 1 ]] || ! curl --noproxy '*' -fsS --connect-timeout 2 --max-time 4 "$url/" >/dev/null 2>&1; then
    echo "Подключаю SSH-проброс к HAProxy."
    ssh -o BatchMode=yes -o ConnectTimeout=5 -o ExitOnForwardFailure=yes -N -L 127.0.0.1:38480:127.0.0.1:28480 "$primary" &
    tunnels+=("$!")
    url="http://127.0.0.1:38480"
    access="HAProxy через SSH"
    for ((attempt = 0; attempt < 10; attempt++)); do
        if curl --noproxy '*' -fsS --max-time 2 "$url/" >/dev/null 2>&1; then break; fi
        sleep 1
    done
fi
if [[ ${HW4_PUBLIC:-0} == 1 ]]; then
    cloudflare_log=$(mktemp)
    cloudflared tunnel --no-autoupdate --protocol http2 --url "$url" > "$cloudflare_log" 2>&1 &
    tunnels+=("$!")
    for ((attempt = 0; attempt < 30; attempt++)); do
        public_url=$(grep -Eo 'https://[a-z0-9-]+[.]trycloudflare[.]com' "$cloudflare_log" | head -1 || true)
        if [[ -n $public_url ]] && curl --noproxy '*' -fsS --max-time 4 "$public_url/health" >/dev/null 2>&1; then
            public_host=${public_url#https://}
            public_ip=$(getent ahostsv4 "$public_host" | awk 'NR == 1 {print $1}' || true)
            if [[ -z $public_ip ]]; then sleep 1; continue; fi
            resolve=(--resolve "$public_host:443:$public_ip")
            url=$public_url
            access="HAProxy через публичный HTTPS-туннель"
            echo "Адрес демонстрации $url"
            break
        fi
        sleep 1
    done
    if [[ $url != https:* ]]; then echo "Публичный туннель не открылся, проверяю через SSH."; fi
fi
before=$(samples)
echo "Запросы к $access"
echo "$before" | sort | uniq -c
grep -Fxq 'Hello from vps-1' <<< "$before"
grep -Fxq 'Hello from vps-2' <<< "$before"

echo "Останавливаю backend vps-2"
connect "$secondary" "systemctl stop '$name'"
await_states $'vps-1 UP\nvps-2 DOWN'
after=$(samples)
echo "$after" | sort | uniq -c
[[ $(sort -u <<< "$after") == 'Hello from vps-1' ]]

echo "Возвращаю backend vps-2"
connect "$secondary" "systemctl start '$name' 2>/dev/null || systemd-run --quiet --unit='$name' --property=DynamicUser=yes --setenv=DEMO_BACKEND=vps-2 /usr/bin/python3 '$remote/web.py'"
await_states $'vps-1 UP\nvps-2 UP'
probe_direct "$secondary" "$primary_ip"
probe_direct "$primary" "$secondary_ip"
date -u +%FT%TZ
echo "Проверка пройдена. Тестовые сервисы удаляются."
