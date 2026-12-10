#!/usr/bin/env bash
set -euo pipefail

url=$(terraform output -raw url)
probe=$(terraform output -raw probe_ip)
mapfile -t backends < <(terraform output -json web_ips | jq -r '.[]')
jump="ubuntu@$probe"
first="ubuntu@${backends[0]}"
second="ubuntu@${backends[1]}"

get() {
    curl -fsS --connect-timeout 3 --max-time 6 "$url/"
}
backend_ssh() {
    ssh -o BatchMode=yes -o ConnectTimeout=5 -J "$jump" "$@"
}
sample() {
    local count=$1
    for ((i = 0; i < count; i++)); do get || return; done
}

date -u +%FT%TZ
ssh -o BatchMode=yes "$jump" 'hostname; ip -brief address'
first_name=$(backend_ssh "$first" hostname)
second_name=$(backend_ssh "$second" hostname)

echo "Обе ВМ через ALB"
before=$(sample 20)
echo "$before" | sort | uniq -c
grep -Fxq "Hello from $first_name" <<< "$before"
grep -Fxq "Hello from $second_name" <<< "$before"

echo "Останавливаю сервис на $first_name"
trap 'backend_ssh "$first" sudo systemctl start hw4-web' EXIT
backend_ssh "$first" sudo systemctl stop hw4-web
deadline=$((SECONDS + 120))
until [[ $(get 2>/dev/null || true) == "Hello from $second_name" ]] &&
    [[ $(sample 10 2>/dev/null | sort -u) == "Hello from $second_name" ]]; do
    if (( SECONDS >= deadline )); then
        echo "ALB не переключился на здоровую ВМ" >&2
        exit 1
    fi
    sleep 3
done
sample 20 | sort | uniq -c

echo "Доступ с probe напрямую к работающему backend на TCP/8080"
ssh -o BatchMode=yes "$jump" bash -s -- "${backends[1]}" <<'REMOTE'
set -eu
set +e
curl --noproxy '*' -v --connect-timeout 4 --max-time 6 "http://$1:8080/"
status=$?
set -e
echo "curl exit code: $status"
case "$status" in
    7|28) ;;
    *) exit 1 ;;
esac
REMOTE
date -u +%FT%TZ
