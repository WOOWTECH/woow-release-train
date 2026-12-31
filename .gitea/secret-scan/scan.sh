#!/usr/bin/env bash
# 推到公開 GitHub 之前掃密鑰：掃 origin/main 與所有 tag 的完整歷史，有命中就以非 0 結束。
# 要在 git fetch 之後、git push 之前執行，掃到的才會等於推出去的。
# 正本在 Gitea 的 woow-paas/gitleaks-scan，要改先改那裡，再用 install.sh 複製過來。
# 本機測試可以用環境變數 GITLEAKS 指定執行檔，不下載。
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
version=8.30.1
main=refs/remotes/origin/main
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "::error::$1"; exit 1; }

git rev-parse --verify -q "$main^{commit}" >/dev/null || fail "找不到 $main，沒有東西可以掃"

gitleaks="${GITLEAKS:-}"
if [ -z "$gitleaks" ]; then
  case "$(uname -m)" in
    x86_64) arch=x64 sum=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
    aarch64) arch=arm64 sum=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080 ;;
    *) fail "沒有對應 $(uname -m) 的 gitleaks" ;;
  esac
  curl -fsSL --retry 3 --max-time 120 -o "$work/gitleaks.tar.gz" \
    "https://github.com/gitleaks/gitleaks/releases/download/v$version/gitleaks_${version}_linux_$arch.tar.gz" \
    || fail "下載 gitleaks 失敗"
  echo "$sum  $work/gitleaks.tar.gz" | sha256sum -c --quiet - || fail "gitleaks 的 checksum 不符"
  tar -xzf "$work/gitleaks.tar.gz" -C "$work" gitleaks
  gitleaks="$work/gitleaks"
fi

# 掃 .git 目錄而不是工作目錄：repo 裡的 .gitleaks.toml、.gitleaksignore 才不會生效。
# --remerge-diff：只在 merge commit 裡加入的內容，預設的 git log -p 看不到。
# 報告只留位置（commit:檔案:規則:行號），不含命中的內容。
printf '{{range .}}{{.Fingerprint}}\n{{end}}' > "$work/report.tmpl"
status=0
"$gitleaks" git "$(git rev-parse --absolute-git-dir)" \
  --config "$here/gitleaks.toml" --gitleaks-ignore-path "$here/exceptions.txt" \
  --ignore-gitleaks-allow --redact --no-banner --no-color --exit-code 2 \
  --log-opts="--remerge-diff $main --tags" \
  --report-format template --report-template "$work/report.tmpl" --report-path "$work/found" \
  2> "$work/log" || status=$?

if [ "$status" -eq 2 ]; then
  sort -u "$work/found"
  fail "上面的位置看起來是密鑰，已停止推送。先撤銷那組密鑰；撤銷後或確認是誤判，再把那一行加進 .gitea/secret-scan/exceptions.txt"
fi
[ "$status" -eq 0 ] || { cat "$work/log"; fail "gitleaks 執行失敗（結束代碼 $status）"; }

# 範圍有問題時，gitleaks 會掃 0 個 commit 仍回報成功，所以要自己檢查。
scanned="$(sed -n 's/.* \([0-9][0-9]*\) commits scanned.*/\1/p' "$work/log")"
[ "${scanned:-0}" -gt 0 ] || { cat "$work/log"; fail "gitleaks 沒有掃到任何 commit"; }
echo "密鑰掃描通過：掃了 $scanned 個有內容變更的 commit（main 與 tag 共 $(git rev-list --count "$main" --tags) 個）"
