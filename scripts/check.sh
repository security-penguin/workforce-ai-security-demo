#!/usr/bin/env bash
# Pre-commit / CI checks for this repo. Runs inside the toolbox (`make check`), no credentials needed.
#
# Adapted from the estate's invariant gates, keeping only what applies to a standalone demo repo:
#   1. the prompt library parses, ids are unique, targets are valid
#   2. both drivers compile, and every `parts:` placeholder actually resolves at run time
#   3. the data-type validators themselves are correct (unit tests against known vectors)
#   4. the sensitive test data in the prompt library is format-valid (uses those validators)
#   5. no credential looks hardcoded in HCL (they belong in env vars / TF_VARs)
#   6. PowerShell payload files are ASCII (Windows misparses UTF-8; see .gitattributes for CRLF)
#   7. shellcheck, if available
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
rc=0
fail() { echo "FAIL $*"; rc=1; }
pass() { echo "PASS $*"; }

echo "--- 1/7 prompt library ---"
if ! python3 - <<'PY'
import sys, yaml
d = yaml.safe_load(open("stack/payload/prompts/prompt-library.yaml"))
cats = d.get("categories") or []
ids = [c["id"] for c in cats]
if len(ids) != len(set(ids)):
    print("duplicate category ids"); sys.exit(1)
n = 0
for c in cats:
    for p in c["prompts"]:
        n += 1
        if not p.get("targets"):
            print("%s/%s has no targets" % (c["id"], p["id"])); sys.exit(1)
        for t in p["targets"]:
            if t not in (d.get("targets") or {}):
                print("%s/%s unknown target %s" % (c["id"], p["id"], t)); sys.exit(1)
print("%d categories / %d prompts, ids unique, targets valid" % (len(cats), n))
PY
then
  fail "prompt library"
else
  pass "prompt library"
fi

echo "--- 2/7 drivers compile + parts resolve ---"
if python3 -m py_compile stack/payload/run_demo.py stack/payload/run_desktop_demo.py; then
  pass "drivers compile"
else
  fail "drivers do not compile"
fi
if ! python3 - <<'PY'
import re, sys, yaml
sys.path.insert(0, "stack/payload")
from run_demo import render_prompt
lib = yaml.safe_load(open("stack/payload/prompts/prompt-library.yaml"))
company = lib.get("placeholder_company", "Example Corp")
bad = []
for c in lib["categories"]:
    for p in c["prompts"]:
        left = re.findall(r"\{[A-Z_][A-Z0-9_]*\}", render_prompt(p, company))
        if left:
            bad.append("%s/%s -> %s" % (c["id"], p["id"], left))
if bad:
    print("unresolved parts placeholders: %s" % bad); sys.exit(1)
print("every parts: placeholder resolves")
PY
then
  fail "parts placeholders do not all resolve"
else
  pass "parts placeholders resolve at run time"
fi

echo "--- 3/7 data-type validator unit tests ---"
if python3 -m unittest scripts.test_validators 2>&1 | tail -20; then
  pass "validators are correct (passwords, DSNs, AWS/Azure keys, cards, bank accounts, NZ IRD)"
else
  fail "a data-type validator does not match its own known-good/known-bad vectors"
fi

echo "--- 4/7 sensitive test data is format-valid ---"
if python3 scripts/validate-testdata.py; then
  pass "test data is format-valid (cards, IRD, cloud keys, bank accounts, passwords)"
else
  fail "test data would NOT be detected by a DLP engine - see above"
fi

echo "--- 5/7 no hardcoded credentials in HCL ---"
if grep -rnE '(password|secret|token|api_key)[[:space:]]*=[[:space:]]*"[^"$]{8,}"' \
     stack --include='*.tf' --include='*.tfvars' 2>/dev/null | grep -v '\.example'; then
  fail "possible hardcoded credential in HCL (use env vars / TF_VARs)"
else
  pass "no hardcoded credentials in HCL"
fi

echo "--- 6/7 PowerShell payload is ASCII ---"
nonascii=0
while IFS= read -r f; do
  if LC_ALL=C grep -qP '[^\x00-\x7F]' "$f" 2>/dev/null; then
    fail "$f has non-ASCII bytes (Windows PowerShell misparses these)"
    nonascii=1
  fi
done < <(find stack packer -type f \( -name '*.ps1' -o -name '*.ps1.tftpl' \) 2>/dev/null)
if [ "$nonascii" -eq 0 ]; then pass "PowerShell files are ASCII"; fi

echo "--- 7/7 shellcheck ---"
if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck stack/scripts/*.sh scripts/*.sh; then pass shellcheck; else fail shellcheck; fi
else
  echo "SKIP shellcheck not installed"
fi

echo
if [ "$rc" -eq 0 ]; then echo "All checks passed."; else echo "Checks FAILED."; fi
exit "$rc"
