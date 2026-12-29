#!/bin/bash
# Typed lists, stacks, the stress audit, test-harness helpers, `bk api show` docs and recipes. No windows, no simulator.
# BK_AUDIT_BUDGET_MS is how long one all-axes stress audit may take: 300 on an idle Mac, 1500 on a shared runner.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH" BK_BACKGROUND=1
BUDGET="${BK_AUDIT_BUDGET_MS:-$([[ -n "${CI:-}" ]] && echo 1500 || echo 300)}"
TIMED="stress audit of a clean app finds nothing on any axis"

# Every test in the new files, and those added to existing ones
new_tests() {
    sed -nE 's/^test "([^"]+)".*/\1/p' bloodkit/src/ui_{typed,stack,locale}_tests.blood
    sed -nE 's/^test "((stress|pure audit|something pressable)[^"]*)".*/\1/p' bloodkit/src/ui_audit_vm_tests.blood
    sed -nE 's/^test "(harness [^"]*)".*/\1/p' bloodkit/src/ui_test_harness_tests.blood
    sed -nE 's/^test "((selection fills past|a CRLF is)[^"]*)".*/\1/p' bloodkit/src/ui_text_layout.blood
}
names=()
while IFS= read -r name; do names+=(-k "$name"); done <<<"$(new_tests)"
want=$((${#names[@]} / 2))
[[ "$want" -ge 23 ]] || { echo "found only $want tests" >&2; exit 1; }

echo "== $want VM tests"
out="$(blood test bloodkit "${names[@]}" --engine vm 2>&1)" || { echo "$out" >&2; exit 1; }
grep -q "executed=$want passed=$want failed=0 skipped=0 refused=0" <<<"$out" || { echo "$out" >&2; exit 1; }
grep "passed=" <<<"$out"

# Timed on its own, so the other tests don't compete for the cores
echo "== stress audit time (budget $BUDGET ms)"
out="$(BLOOD_NO_VERDICT_CACHE=1 blood test bloodkit -k "$TIMED" --engine vm --slowest 1 2>&1)" || { echo "$out" >&2; exit 1; }
ms="$(sed -nE "s/^ *([0-9]+) ms +bloodkit\.$TIMED.*/\1/p" <<<"$out")"
[[ -n "$ms" ]] || { echo "no time reported:" >&2; echo "$out" >&2; exit 1; }
echo "all five axes: $ms ms"
timed_ok=1
[[ "$ms" -le "$BUDGET" ]] || timed_ok=0

echo "== api docs"
python3 scripts/test-api-lint.py
echo "== recipes"
python3 scripts/test-recipes.py

[[ "$timed_ok" == 1 ]] || { echo "FAIL: the stress audit took $ms ms, over $BUDGET ms (load: $(uptime | sed 's/.*averages*: //'))" >&2; exit 1; }
echo "R4-P2 ok"
