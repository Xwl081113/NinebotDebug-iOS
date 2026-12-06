#!/usr/bin/env bash
#
# 将本工程推送到 GitHub。
#
#   ./publish.sh <github-token> [repo-name] [account]
#
# token 需要 repo 权限（首次创建仓库用 classic token 的 repo scope，
# 或 fine-grained token 的 "Administration: read/write" + "Contents: read/write"）。
# 不传 account 时用 token 所属用户。
#
set -euo pipefail

TOKEN="${1:-}"
REPO="${2:-NinebotDebug-iOS}"
ACCOUNT="${3:-}"

if [ -z "$TOKEN" ] || [ "$TOKEN" = "<你的 GitHub Token>" ]; then
  echo "用法: ./publish.sh <github-token> [repo-name] [account]" >&2
  echo "错误: 缺少有效的 GitHub Token。" >&2
  exit 1
fi

command -v curl >/dev/null || { echo "需要 curl"; exit 1; }
command -v git  >/dev/null || { echo "需要 git";  exit 1; }
command -v python3 >/dev/null || { echo "需要 python3"; exit 1; }

API="https://api.github.com"
AUTH_HEADER="Authorization: Bearer ${TOKEN}"
API_VERSION="X-GitHub-Api-Version: 2022-11-28"

json_field() {
  python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get(sys.argv[1],"") if isinstance(d,dict) else "")' "$1"
}

echo "==> 校验 Token"
ME_JSON=$(curl -sf -H "$AUTH_HEADER" -H "$API_VERSION" "${API}/user") || {
  echo "Token 无效或网络不可达" >&2
  exit 1
}
LOGIN=$(printf '%s' "$ME_JSON" | json_field login)
if [ -z "$LOGIN" ]; then
  echo "无法读取 token 归属账号" >&2
  exit 1
fi
if [ -z "$ACCOUNT" ]; then
  ACCOUNT="$LOGIN"
fi
echo "    账号: ${ACCOUNT}"

echo "==> 检查仓库 ${ACCOUNT}/${REPO}"
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
  -H "$AUTH_HEADER" -H "$API_VERSION" "${API}/repos/${ACCOUNT}/${REPO}")

if [ "$HTTP_CODE" = "404" ]; then
  echo "    仓库不存在，创建中…"
  CREATE_BODY=$(python3 - "$REPO" <<'PY'
import json, sys
print(json.dumps({
    "name": sys.argv[1],
    "private": False,
    "has_issues": True,
    "has_wiki": False,
    "description": "Ninebot 仪表固件调试的 iOS 客户端（BLE + Encryption2 + IAP）"
}))
PY
)
  curl -sf -X POST -H "$AUTH_HEADER" -H "$API_VERSION" \
    -H "Content-Type: application/json" \
    -d "$CREATE_BODY" "${API}/user/repos" >/dev/null || {
      echo "创建仓库失败" >&2
      exit 1
    }
elif [ "$HTTP_CODE" != "200" ]; then
  echo "读取仓库状态失败，HTTP ${HTTP_CODE}" >&2
  exit 1
else
  echo "    仓库已存在，直接推送"
fi

REMOTE_URL="https://github.com/${ACCOUNT}/${REPO}.git"
AUTH_REMOTE="https://x-access-token:${TOKEN}@github.com/${ACCOUNT}/${REPO}.git"

cd "$(dirname "$0")"

if [ ! -d .git ]; then
  echo "==> 初始化本地仓库"
  git init -q -b main
fi

git add -A
if git diff --cached --quiet; then
  echo "==> 没有新的改动"
else
  git -c user.name="NinebotDebug" -c user.email="ninebotdebug@users.noreply.github.com" \
    commit -q -m "iOS 客户端：BLE/Encryption2/IAP 移植与固件白名单"
  echo "==> 已提交"
fi

if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "$AUTH_REMOTE"
else
  git remote add origin "$AUTH_REMOTE"
fi

BRANCH=$(git rev-parse --abbrev-ref HEAD)
echo "==> 推送 ${BRANCH} → ${ACCOUNT}/${REPO}"
git push -u origin "$BRANCH"

# 推送完成后把带 token 的 remote 换回普通地址，避免 token 留在 .git/config
git remote set-url origin "$REMOTE_URL"

echo ""
echo "完成: ${REMOTE_URL}"
