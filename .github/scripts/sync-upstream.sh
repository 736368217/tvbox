#!/usr/bin/env bash
set -euo pipefail

branch="$1"
variant="$2"
upstream_ref="upstream/master"
overlay_dir="$(mktemp -d)"
trap 'rm -rf "$overlay_dir"' EXIT

overlay_files=(
  .github/scripts/ensure-aidongman.mjs
  .github/scripts/sync-upstream.sh
  .github/workflows/sync-upstream.yml
  .github/workflows/run.yml
  xiaosa/js/aidongman-drpy-core-lite.min.js
  xiaosa/js/aidongman-drpy2.min.js
  xiaosa/js/爱动漫.js
)

if [[ "$variant" == "search" ]]; then
  overlay_files+=(xiaosa/README.md xiaosa/json/aidongman-ocr.json)
fi

for file in "${overlay_files[@]}"; do
  if [[ -f "$file" ]]; then
    mkdir -p "$overlay_dir/$(dirname "$file")"
    cp "$file" "$overlay_dir/$file"
  fi
done

# 上游清理大小写重复文件（如 cat/js/AppYsV2.js 与 cat/js/appysv2.js 同时存在）时，
# git 会把它判成 modify/delete 冲突（UD：上游删除、我方"修改"）。若本地这份只是与
# 同名兄弟逐字节相同的副本，跟随上游删除即可；否则同步会永久卡在同一个冲突上。
is_case_twin_of_head() {
  local file="$1" dir base cand sibling blob_file blob_sibling
  dir="$(dirname "$file")"
  base="$(basename "$file")"
  blob_file="$(git rev-parse --verify --quiet "HEAD:$file")" || return 1
  sibling=""
  while IFS= read -r cand; do
    [[ -z "$cand" || "$cand" == "$base" ]] && continue
    [[ "${cand,,}" == "${base,,}" ]] || continue
    sibling="$cand"
    break
  done < <(git ls-tree --name-only "HEAD:$dir" 2>/dev/null)
  [[ -n "$sibling" ]] || return 1
  blob_sibling="$(git rev-parse --verify --quiet "HEAD:$dir/$sibling")" || return 1
  [[ "$blob_file" == "$blob_sibling" ]] || return 1
  echo "$dir/$sibling"
  return 0
}

if git merge-base --is-ancestor "$upstream_ref" HEAD; then
  echo "$branch 已包含最新上游提交"
else
  set +e
  git merge --no-ff --no-commit "$upstream_ref"
  merge_status=$?
  set -e

  if (( merge_status != 0 )); then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      code="${line:0:2}"
      file="${line:3}"
      case "$code" in
        UU|AU|UA|DU|UD|AA|DD) ;;
        *) continue ;;
      esac
      if [[ "$file" == "xiaosa/api.json" ]]; then
        git checkout --theirs -- "$file"
        git add -- "$file"
      elif [[ "$code" == "UD" ]] && sibling="$(is_case_twin_of_head "$file")"; then
        echo "跟随上游删除大小写重复副本：$file（与 $sibling 内容相同）"
        git rm -q -f --ignore-unmatch -- "$file" 2>/dev/null || rm -f -- "$file"
      elif printf '%s\n' "${overlay_files[@]}" | grep -Fxq "$file"; then
        echo "保留受保护文件：$file"
      else
        echo "检测到不能自动处理的冲突（$code）：$file" >&2
        exit 1
      fi
    done < <(git -c core.quotePath=false status --porcelain)
  fi
fi

for file in "${overlay_files[@]}"; do
  if [[ -f "$overlay_dir/$file" ]]; then
    mkdir -p "$(dirname "$file")"
    cp "$overlay_dir/$file" "$file"
  fi
done

node .github/scripts/ensure-aidongman.mjs "$variant" "$branch"
node --check xiaosa/js/爱动漫.js
node --input-type=module --check < xiaosa/js/aidongman-drpy2.min.js
node -e "const d=require('./xiaosa/api.json'); if(d.sites.filter(x=>x.key==='爱动漫').length!==1) process.exit(1)"
grep -q 'aidongman-drpy-core-lite.min.js' xiaosa/js/aidongman-drpy2.min.js

git add --all
if git diff --cached --quiet; then
  echo "$branch 无需更新"
  exit 0
fi

git commit -m "sync: update from qist/tvbox master"
git push origin "HEAD:$branch"
