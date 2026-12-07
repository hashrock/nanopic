#!/bin/sh
# NpicApp.tla を TLC で検査する。
#   今のコード（Fixed = FALSE）: 不変条件を 1 つずつ調べ、破れたものは最短の反例を、変わった変数だけに縮めて出す
#   修正後（Fixed = TRUE）: 全部の不変条件をまとめて調べる
# 要るもの: tlc（brew install tlaplus）と Java（brew install openjdk。PATH になければ下の JAVA_BIN を使う）
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=${TMPDIR:-/tmp}/npic-tlc.$$
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT
JAVA_BIN=${JAVA_BIN:-/opt/homebrew/opt/openjdk/bin}
PATH="$JAVA_BIN:$PATH"
cp "$here/NpicApp.tla" "$work/"
cd "$work"

shrink() {
  # TLC の反例のうち、前の状態から変わった変数だけを出す
  python3 -c '
import re, sys
prev, cur, name = {}, {}, None
def flush():
    if name is None: return
    diff = {k: v for k, v in cur.items() if prev.get(k) != v}
    print("  " + name + (": " + ", ".join(f"{k}={v}" for k, v in sorted(diff.items())) if diff else ""))
for line in sys.stdin:
    m = re.match(r"State \d+: <(\w+)", line)
    if m:
        flush(); prev, cur, name = {**prev, **cur}, {}, m.group(1); continue
    m = re.match(r"/\\ (\w+) = (.*)", line.strip())
    if m and name: cur[m.group(1)] = m.group(2)
flush()
'
}

for inv in NotWorkIsDraw EditorTimelineConsistent MotionOnlyInWork NoWorkInPsd OriginalUntouched NeverDemoted MultiPageNotPsd; do
  printf 'CONSTANTS\n Docs = {1, 2}\n MaxPages = 2\n Fixed = FALSE\nSPECIFICATION Spec\nINVARIANTS TypeOK %s\n' "$inv" > "$inv.cfg"
  out=$(tlc -metadir "$work/m-$inv" -config "$inv.cfg" NpicApp.tla 2>&1 || true)
  if echo "$out" | grep -q "No error has been found"; then
    echo "[守られる] $inv ($(echo "$out" | grep -o '[0-9]* distinct states found' | tail -1))"
  else
    echo "[破れる]   $inv"
    echo "$out" | shrink
  fi
done

echo
echo "--- 修正後（Fixed = TRUE）"
tlc -metadir "$work/m-fixed" -config "$here/Fixed.cfg" NpicApp.tla 2>&1 | grep -E "No error|Error:|distinct states found|depth"
