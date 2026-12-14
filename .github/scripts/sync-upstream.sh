#!/usr/bin/env bash
#
# 把上游（PastKing/xi-mail）合并进当前分支。
#
# 特点：
#   - 普通情况：git merge --no-ff upstream/main
#   - 上游强推/重写历史（两边没有共同祖先）：以「上一次合并的上游提交」为
#     三方基准，用 git merge-tree 把上游新内容叠加进来，不会引入无关历史冲突
#   - 任何冲突都不改动工作区：直接失败退出，交由人工处理
#
# 只负责「合并」，不推送。GitHub Actions 由 sync-upstream.yml 在合并成功后推送。
# 本地也可以直接跑：bash .github/scripts/sync-upstream.sh

set -euo pipefail

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/PastKing/xi-mail.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"
UPSTREAM_REF="upstream/${UPSTREAM_BRANCH}"

say() { printf '%s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# 让 workflow 后续步骤能拿到 changed 输出
set_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
}

if ! git remote get-url upstream >/dev/null 2>&1; then
  git remote add upstream "$UPSTREAM_URL"
fi

say "Fetching ${UPSTREAM_REF} ..."
git fetch --no-tags upstream "$UPSTREAM_BRANCH"

UPSTREAM_SHA="$(git rev-parse --short "$UPSTREAM_REF")"
BEFORE="$(git rev-parse HEAD)"

if git merge-base --is-ancestor "$UPSTREAM_REF" HEAD; then
  say "Already up to date with ${UPSTREAM_REF} (${UPSTREAM_SHA})."
  set_output changed false
  exit 0
fi

say "Upstream has new commits:"
git --no-pager log --oneline -n 20 "HEAD..${UPSTREAM_REF}"

if [ "${DRY_RUN:-0}" = "1" ]; then
  say ""
  say "DRY_RUN=1: 检测到上游更新，但不执行合并。"
  set_output changed true
  exit 0
fi

if git merge-base HEAD "$UPSTREAM_REF" >/dev/null 2>&1; then
  say ""
  say "Common ancestor found, merging normally ..."
  if ! git merge --no-ff --no-edit "$UPSTREAM_REF"; then
    git merge --abort 2>/dev/null || true
    fail "merge conflict. Resolve manually, then push."
  fi
else
  say ""
  say "No common ancestor (upstream history was rewritten)."
  say "Using the last synced upstream commit as the 3-way merge base ..."

  BASE="$(git log --merges --format=%P -n 1 | awk '{print $NF}')"
  [ -n "$BASE" ] || fail "cannot determine the last synced upstream commit (no merge commit found)."
  git cat-file -e "${BASE}^{commit}" 2>/dev/null || fail "last synced upstream commit ${BASE} is missing locally."
  say "Base: $(git rev-parse --short "$BASE")"

  MERGE_OUT="$(git merge-tree --write-tree --merge-base="$BASE" HEAD "$UPSTREAM_REF")" || {
    printf '%s\n' "$MERGE_OUT" >&2
    fail "content merge conflict. Resolve manually."
  }

  TREE="$MERGE_OUT"
  NEW="$(git commit-tree "$TREE" \
    -p HEAD -p "$UPSTREAM_REF" \
    -m "Merge remote-tracking branch 'upstream/${UPSTREAM_BRANCH}'")"
  git reset --hard "$NEW" >/dev/null
fi

AFTER="$(git rev-parse HEAD)"
if [ "$BEFORE" = "$AFTER" ]; then
  say "No change after merge."
  set_output changed false
  exit 0
fi

say ""
say "Merged: $(git log --oneline -n 1)"
set_output changed true
set_output sha "$AFTER"
