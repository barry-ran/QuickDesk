#!/usr/bin/env bash
# 离线验证部署脚本和 Compose 配置，不拉取镜像或启动容器。
set -euo pipefail

server_dir=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
cleanup() {
    rm -f -- "$scratch/.env" "$scratch/deploy-pull.sh" "$scratch/docker-compose.yml"
    rmdir -- "$scratch"
}
trap cleanup EXIT
cp "$server_dir"/{docker-compose.yml,deploy-pull.sh} "$scratch"
cd "$scratch"
unset SERVER_PORT IMAGE_TAG CONTAINER_NAME COMPOSE_PROJECT_NAME
export DATA_DIR="$scratch"
printf '%s\n' SERVER_PORT=9080 RUN_AUTO_MIGRATE=true > .env

if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
    docker compose config --quiet
    IMAGE_TAG=4.3.2.0 docker compose config --images |
        grep -Fxq 'ghcr.io/barry-ran/quickdesk-signaling:4.3.2.0'
    rendered=$(docker compose config)
    grep -Eq 'SERVER_PORT: "?8000"?$' <<< "$rendered"
    grep -Eq 'published: "?9080"?$' <<< "$rendered"
    grep -Eq 'target: 8000$' <<< "$rendered"
else
    echo "跳过 Compose 配置展开检查，本机未安装 Docker Compose。"
fi

check_pull() (
    export expected_tag=$1 expected_port=$2
    shift 2
    export pulled=false started=false healthy=false
    docker() {
        [[ "$IMAGE_TAG" == "$expected_tag" && "$SERVER_PORT" == "$expected_port" ]] || exit 1
        case "$*" in
            'compose pull') pulled=true ;;
            'compose up -d --force-recreate')
                [[ "$pulled" == true ]] || exit 1
                started=true
                ;;
            *) exit 1 ;;
        esac
    }
    curl() {
        [[ "$started" == true && "$2" == "http://127.0.0.1:$expected_port/health" ]] || exit 1
        healthy=true
    }
    export -f docker curl
    bash -c 'source "$0" "$@" >/dev/null; [[ "$healthy" == true ]]' ./deploy-pull.sh "$@"
)

check_pull latest 9080
check_pull vnext 9080 vnext
check_pull 4.3.2.0 9080 4.3.2.0
check_pull 4.3.2.0 9090 v4.3.2.0 --port 9090
echo "通过默认版本、版本前缀、自定义标签、端口映射与健康检查测试。"

# 慢启动并不等于数据损坏。仅执行 Redis 启动片段，所有外部操作均由桩替代。
check_redis() (
    export REDIS_DIR="$scratch" LOG_DIR="$scratch"
    redis-server() {
        [[ " $* " == *" --notify-keyspace-events Ex "* ]] || exit 90
    }
    redis-cli() {
        [[ "$1" == ping ]] || exit 91
        printf '%s\n' "$1:$reply"
    }
    sleep() { :; }
    rm() { exit 92; }
    local reply=$1
    source <(sed -n '/^# ---- Redis ----/,/^# ---- Signaling Server ----/p' "$server_dir/start.sh")
)

check_redis PONG
result=0
check_redis LOADING >/dev/null 2>&1 || result=$?
if [[ "$result" != 1 ]]; then
    echo "Redis 就绪检查失败时应保留数据并退出，实际返回 $result" >&2
    exit 1
fi
echo "通过 Redis 正常启动与加载超时保护测试。"
