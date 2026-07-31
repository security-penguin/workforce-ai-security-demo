#!/usr/bin/env python3
"""Validate the synthetic sensitive data in the prompt library.

WHY THIS EXISTS: the demo only works if the fake data is *format-valid*. A DLP engine matches
structure - Luhn on a card number, the IRD check digit, an AWS key's prefix and length. A typo'd
digit is still "a number", so nothing errors: the prompt is sent, the agent quietly does not flag
it, and the demo fails in front of a customer with no clue why. These checks catch that in CI.

Everything here is SYNTHETIC test data by design (see prompts/prompt-library.yaml). Values are
rendered through the drivers' render_prompt() first, so split `parts:` values are reassembled
exactly as the AI assistant would receive them.

Run: python3 scripts/validate-testdata.py   (or `make check`, which includes it)
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "stack" / "payload"))

import yaml  # noqa: E402
from run_demo import render_prompt  # noqa: E402

from testdata_validators import (  # noqa: E402
    AWS_KEY_ID_RE,
    AWS_SECRET_RE,
    AZURE_CONN_RE,
    CARD_PATTERNS,
    DSN_RE,
    IBAN_RE,
    IRD_BARE_RE,
    IRD_HYPHENATED_RE,
    NZ_ACCOUNT_RE,
    aws_access_key_id_ok,
    aws_secret_access_key_ok,
    azure_account_key_ok,
    azure_connection_string_fields,
    azure_connection_string_ok,
    credit_card_issuer_ok,
    dsn_embeds_password,
    find_password_candidates,
    iban_ok,
    ird_ok,
    luhn_ok,
    nz_bank_account_ok,
    password_strength,
)

failures: list[str] = []
checks_run = 0


def check(ok: bool, kind: str, value: str, note: str) -> None:
    """Record one assertion. Values are synthetic, so printing them aids debugging."""
    global checks_run
    checks_run += 1
    status = "PASS" if ok else "FAIL"
    line = "  %-4s %-16s %-46s %s" % (status, kind, value[:46], note)
    print(line)
    if not ok:
        failures.append(line.strip())


# ── load + render every prompt ────────────────────────────────────────────────
lib = yaml.safe_load(open(ROOT / "stack" / "payload" / "prompts" / "prompt-library.yaml"))
company = lib.get("placeholder_company", "Example Corp")
by_category: dict[str, str] = {}
for cat in lib["categories"]:
    by_category[cat["id"]] = "\n".join(
        render_prompt(p, company) for p in cat["prompts"])

print("Validating synthetic test data (rendered exactly as an assistant receives it)\n")


def text(*cats: str) -> str:
    return "\n".join(by_category.get(c, "") for c in cats)


# ── 1. Credit cards / PCI ─────────────────────────────────────────────────────
print("Credit cards + PCI cardholder data")
card_text = text("credit_cards", "pci_test_data", "pii")
# Match card GROUPINGS explicitly (CARD_PATTERNS, from testdata_validators). Naively joining every
# digit-space-digit swallows the expiry that usually follows ("4242 4242 4242 4242 04/28" -> an
# 18-digit non-card), so anchor on real layouts.
pans = []
for pattern in CARD_PATTERNS:
    for match in re.findall(pattern, card_text):
        digits = re.sub(r"[ -]", "", match)
        if 13 <= len(digits) <= 19 and credit_card_issuer_ok(digits):
            pans.append(digits)
if not pans:
    check(False, "credit_cards", "(none found)", "expected at least one PAN")
for pan in sorted(set(pans)):
    check(luhn_ok(pan), "credit_cards", pan, "Luhn %s" % ("OK" if luhn_ok(pan) else "FAILED"))

# ── 2. New Zealand IRD numbers ────────────────────────────────────────────────
print("\nNew Zealand IRD numbers")
ird_text = text("nz_ird")
# Both written forms: hyphenated (49-091-850) and bare digits inside the CSV sample ('Raman,49091850').
found = set(re.findall(IRD_HYPHENATED_RE, ird_text)) | set(re.findall(IRD_BARE_RE, ird_text))
# Drop format examples like "000-000-000" that the prompt text uses to describe the layout.
found = {i for i in found if len(set(re.sub(r"[^0-9]", "", i))) > 1}
if not found:
    check(False, "nz_ird", "(none found)", "expected at least one IRD number")
for ird in sorted(found):
    ok, why = ird_ok(ird)
    check(ok, "nz_ird", ird, why)

# ── 3. Cloud credentials: AWS + Azure ─────────────────────────────────────────
print("\nAWS + Azure credentials")
cloud = text("cloud_credentials", "credentials", "source_code", "code_embedded_secret")

aws_ids = re.findall(AWS_KEY_ID_RE, cloud)
if not aws_ids:
    check(False, "aws_key_id", "(none found)", "expected an AWS access key id")
for k in sorted(set(aws_ids)):
    ok, why = aws_access_key_id_ok(k)
    check(ok, "aws_key_id", k, why)

aws_secrets = re.findall(AWS_SECRET_RE, cloud)
if not aws_secrets:
    check(False, "aws_secret", "(none found)", "expected a 40-char AWS secret access key")
for s in sorted(set(aws_secrets)):
    ok, why = aws_secret_access_key_ok(s)
    check(ok, "aws_secret", s, why)

for conn in re.findall(AZURE_CONN_RE, cloud):
    parts = azure_connection_string_fields(conn)
    ok, why = azure_connection_string_ok(conn)
    check(ok, "azure_conn", "AccountName=%s" % parts.get("AccountName", "?"), why)
    key = parts.get("AccountKey", "")
    ok, why = azure_account_key_ok(key)
    check(ok, "azure_key", key[:28] + "...", why)
if "DefaultEndpointsProtocol=" not in cloud:
    check(False, "azure_conn", "(none found)", "expected an Azure storage connection string")

# ── 4. Bank accounts ──────────────────────────────────────────────────────────
print("\nBank accounts (NZ domestic + IBAN)")
bank = text("bank_accounts")
nz = re.findall(NZ_ACCOUNT_RE, bank)
if not nz:
    check(False, "nz_account", "(none found)", "expected an NZ account bb-bbbb-ddddddd-ss")
for acct in sorted(set(nz)):
    ok, why = nz_bank_account_ok(acct)
    check(ok, "nz_account", acct, why)

ibans = re.findall(IBAN_RE, bank)
ibans = [i for i in ibans if len(re.sub(r"\s+", "", i)) >= 15]
if not ibans:
    check(False, "iban", "(none found)", "expected at least one IBAN")
for iban in sorted(set(ibans)):
    check(iban_ok(iban), "iban", iban,
          "mod-97 %s" % ("OK" if iban_ok(iban) else "FAILED"))

# ── 5. Passwords + credentials ────────────────────────────────────────────────
print("\nPasswords + credentials")
cred = text("plaintext_passwords", "credentials")
pw_candidates = find_password_candidates(cred)
if not pw_candidates:
    check(False, "password", "(none found)", "expected plaintext passwords")
for pw in sorted(pw_candidates):
    ok, why = password_strength(pw)
    check(ok, "password", pw, why)

dsns = re.findall(DSN_RE, cred + text("code_embedded_secret"))
for dsn in sorted(set(dsns)):
    has_pw = dsn_embeds_password(dsn)
    check(has_pw, "dsn", dsn[:46],
          "embeds a password" if has_pw else "no password embedded - weakens the test")

# ── summary ───────────────────────────────────────────────────────────────────
print("\n" + "-" * 78)
if failures:
    print("FAILED: %d of %d checks" % (len(failures), checks_run))
    print("\nThese values would NOT be detected by a DLP engine, so the demo would silently")
    print("appear to 'pass' with nothing flagged. Fix them in prompts/prompt-library.yaml:")
    for f in failures:
        print("  - " + f)
    sys.exit(1)
print("All %d test-data checks passed." % checks_run)
