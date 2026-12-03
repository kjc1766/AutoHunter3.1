#!/usr/bin/env bash
# ============================================================================
#  AutoHunter 容器守护脚本
#
#  背景（2026-12-03 实测事故）：
#    1.6G 小内存机器上 Chrome/Playwright 触发 OOM，内核只杀了 chrome-headless
#    子进程，uvicorn 主进程残留 —— docker 认为容器「活着」，
#    restart: unless-stopped 不触发，Web 却一直 502。
#    从外部看是「docker ps 显示 Up 25 hours，但网页打不开」。
#
#  本脚本做三件事：
#    1. 容器不存在 / 已退出 → 重新拉起
#    2. 容器存在但 health=unhealthy → 重启
#    3. 容器存在但 health=none（老配置）→ 直接探 /health，不通则重启
#
#  用法（crontab，每 5 分钟一次）：
#    */5 * * * * /root/autohunter-3.1/scripts/watchdog.sh >> /var/log/ah-watchdog.log 2>&1
# ============================================================================
set -uo pipefail

CONTAINER="${AH_CONTAINER:-autohunter31}"
COMPOSE_DIR="${AH_COMPOSE_DIR:-/root/autohunter-3.1}"
HEALTH_URL="http://127.0.0.1:${AH_PORT:-18800}/health"
LOG_PREFIX="[$(date '+%F %T')]"

log() { echo "$LOG_PREFIX $*"; }

# ---- 1. 容器不存在或已退出 ----
if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
    log "容器 $CONTAINER 不存在，尝试拉起"
    cd "$COMPOSE_DIR" 2>/dev/null && docker compose up -d 2>&1 | tail -3
    exit 0
fi

state=$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo "unknown")
if [ "$state" != "running" ]; then
    log "容器状态=$state（非 running），重启"
    docker start "$CONTAINER" 2>&1 | tail -1
    exit 0
fi

# ---- 2. 有 healthcheck 时看状态 ----
health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$CONTAINER" 2>/dev/null || echo "none")

if [ "$health" = "unhealthy" ]; then
    log "health=unhealthy，重启容器"
    docker restart "$CONTAINER" 2>&1 | tail -1
    exit 0
fi

# ---- 3. 无 healthcheck 或 starting：直接探活兜底 ----
if [ "$health" = "none" ] || [ "$health" = "starting" ]; then
    # 容器刚启动时 /health 可能还没就绪，先看启动时长，避免启动中被打断
    started=$(docker inspect -f '{{.State.StartedAt}}' "$CONTAINER" 2>/dev/null)
    started_epoch=$(date -d "$started" +%s 2>/dev/null || echo 0)
    now_epoch=$(date +%s)
    age=$(( now_epoch - started_epoch ))

    if [ "$age" -lt 180 ]; then
        log "容器启动 ${age}s（<180s），跳过探活"
        exit 0
    fi

    if ! curl -sf -m 8 -o /dev/null "$HEALTH_URL"; then
        log "health=$health 且 $HEALTH_URL 不通（容器已运行 ${age}s），判定卡死，重启"
        docker restart "$CONTAINER" 2>&1 | tail -1
        exit 0
    fi
fi

log "正常：state=$state health=$health"
