#!/usr/bin/env bash
# 把宿主机 /root/autohunter-3.1/app 的源码同步进正在运行的容器。
#
# 为什么需要这个脚本：
#   本机 docker 镜像加速器（轩辕镜像免费节点）经常 "繁忙" 拒绝拉基础镜像，
#   `docker compose build` 会直接失败（denied: 免费节点当前繁忙）。
#   此时无法重建镜像，只能用 docker cp 把改动注入运行中的容器。
#
# 局限（务必知道）：
#   docker cp 注入只写容器可写层。`docker rm` 重建容器会丢失，必须重新执行本脚本。
#   一旦能重建镜像，就优先重建，不要长期依赖注入。
#
# 用法：bash scripts/sync_to_container.sh [容器名]

set -euo pipefail

CONTAINER="${1:-autohunter31}"
SRC="/root/autohunter-3.1/app"

# 需要同步的文件（相对 app/ 的路径）
FILES=(
  schemas.py
  db/session.py
  orchestrator.py
  main.py
  agents/worker.py
  agents/collector.py
  agents/manual_targets.py
  agents/site_collab.py
  tools/executor.py
  tools/js_deep.py
)

if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
  echo "容器不存在: $CONTAINER" >&2
  exit 1
fi

echo "=== 1. 备份容器内原文件 -> /tmp/app_backup ==="
for f in "${FILES[@]}"; do
  d=$(dirname "$f")
  docker exec "$CONTAINER" sh -c "mkdir -p /tmp/app_backup/$d && cp /app/app/$f /tmp/app_backup/$d/ 2>/dev/null || true"
done
echo "  备份完成"

echo "=== 2. 注入 ==="
for f in "${FILES[@]}"; do
  docker cp "$SRC/$f" "$CONTAINER:/app/app/$f"
  echo "  $f"
done

echo "=== 3. 语法检查 ==="
docker exec "$CONTAINER" sh -c 'cd /app && python -m compileall -q app/ && echo COMPILE_OK'

echo "=== 4. 重启 ==="
docker restart "$CONTAINER" >/dev/null
for i in $(seq 1 12); do
  sleep 5
  code=$(docker exec "$CONTAINER" sh -c 'curl -s -m 5 -o /dev/null -w "%{http_code}" http://127.0.0.1:18800/health' 2>/dev/null || echo 000)
  echo "  ${i}0s -> $code"
  [ "$code" = "200" ] && break
done

echo "=== 5. 验证关键修复 ==="
docker exec "$CONTAINER" sh -c 'grep -c uncertain_attempts /app/app/schemas.py' | \
  xargs -I{} echo "  schemas.uncertain_attempts 出现次数: {}"
docker exec "$CONTAINER" sh -c 'wc -l < /app/app/orchestrator.py' | \
  xargs -I{} echo "  orchestrator.py 行数: {}"
echo "完成"
