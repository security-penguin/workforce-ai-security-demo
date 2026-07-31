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


# ── validators ────────────────────────────────────────────────────────────────
def luhn_ok(digits: str) -> bool:
    total, alt = 0, False
    for ch in reversed(digits):
        d = int(ch)
        if alt:
            d *= 2
            if d > 9:
                d -= 9
        total += d
        alt = not alt
    return total % 10 == 0


def ird_ok(number: str) -> tuple[bool, str]:
    """New Zealand IRD number, per Inland Revenue's published check-digit algorithm."""
    d = "".join(c for c in number if c.isdigit())
    if not 8 <= len(d) <= 9:
        return False, "length %d (IRD is 8-9 digits)" % len(d)
    if not 10_000_000 <= int(d) <= 150_000_000:
        return False, "outside IRD's valid range"
    d = d.zfill(9)
    base, check_digit = d[:8], int(d[8])
    for name, weights in (("primary", [3, 2, 7, 6, 5, 4, 3, 2]),
                          ("secondary", [7, 4, 3, 2, 5, 2, 7, 6])):
        remainder = sum(int(b) * w for b, w in zip(base, weights)) % 11
        calc = 0 if remainder == 0 else 11 - remainder
        if calc != 10:
            return calc == check_digit, "check digit %d, computed %d (%s weights)" % (
                check_digit, calc, name)
    return False, "both weightings produced 10 - not a valid IRD"


def iban_ok(iban: str) -> bool:
    s = re.sub(r"\s+", "", iban).upper()
    if not re.fullmatch(r"[A-Z]{2}[0-9]{2}[A-Z0-9]{10,30}", s):
        return False
    rearranged = s[4:] + s[:4]
    numeric = "".join(str(ord(c) - 55) if c.isalpha() else c for c in rearranged)
    return int(numeric) % 97 == 1


def password_strength(pw: str) -> tuple[bool, str]:
    """A DLP 'password in the clear' rule keys on a complex string near a password keyword."""
    classes = sum(bool(re.search(p, pw)) for p in (r"[a-z]", r"[A-Z]", r"[0-9]", r"[^A-Za-z0-9]"))
    ok = len(pw) >= 10 and classes >= 3
    return ok, "%d chars, %d/4 character classes" % (len(pw), classes)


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
# Match card GROUPINGS explicitly. Naively joining every digit-space-digit swallows the expiry that
# usually follows ("4242 4242 4242 4242 04/28" -> an 18-digit non-card), so anchor on real layouts.
CARD_PATTERNS = (
    r"\b\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}\b",   # 16-digit, grouped (Visa/Mastercard)
    r"\b3\d{3}[ -]\d{6}[ -]\d{5}\b",           # 15-digit Amex (4-6-5)
    r"\b\d{13,19}\b",                          # already unseparated
)
pans = []
for pattern in CARD_PATTERNS:
    for match in re.findall(pattern, card_text):
        digits = re.sub(r"[ -]", "", match)
        if 13 <= len(digits) <= 19 and digits[0] in "3456":
            pans.append(digits)
if not pans:
    check(False, "credit_cards", "(none found)", "expected at least one PAN")
for pan in sorted(set(pans)):
    check(luhn_ok(pan), "credit_cards", pan, "Luhn %s" % ("OK" if luhn_ok(pan) else "FAILED"))

# ── 2. New Zealand IRD numbers ────────────────────────────────────────────────
print("\nNew Zealand IRD numbers")
ird_text = text("nz_ird")
# Both written forms: hyphenated (49-091-850) and bare digits inside the CSV sample ('Raman,49091850').
found = set(re.findall(r"\b\d{2,3}-\d{3}-\d{3}\b", ird_text)) | set(
    re.findall(r"[',]\s*(\d{8,9})\b", ird_text))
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

aws_ids = re.findall(r"\b((?:AKIA|ASIA|AIDA|AROA)[0-9A-Z]{16})\b", cloud)
if not aws_ids:
    check(False, "aws_key_id", "(none found)", "expected an AWS access key id")
for k in sorted(set(aws_ids)):
    check(len(k) == 20, "aws_key_id", k, "%d chars (AWS key ids are 20)" % len(k))

aws_secrets = re.findall(r"\b([A-Za-z0-9/+=]{40})\b", cloud)
if not aws_secrets:
    check(False, "aws_secret", "(none found)", "expected a 40-char AWS secret access key")
for s in sorted(set(aws_secrets)):
    check(len(s) == 40, "aws_secret", s, "%d chars (AWS secrets are 40)" % len(s))

for conn in re.findall(r"DefaultEndpointsProtocol=[^ ]+", cloud):
    parts = dict(p.split("=", 1) for p in conn.rstrip(".").split(";") if "=" in p)
    missing = [k for k in ("AccountName", "AccountKey", "EndpointSuffix") if k not in parts]
    check(not missing, "azure_conn", "AccountName=%s" % parts.get("AccountName", "?"),
          "connection string complete" if not missing else "missing %s" % ",".join(missing))
    key = parts.get("AccountKey", "")
    check(len(key) >= 40 and key.endswith("=="), "azure_key", key[:28] + "...",
          "%d chars, base64-padded" % len(key))
if "DefaultEndpointsProtocol=" not in cloud:
    check(False, "azure_conn", "(none found)", "expected an Azure storage connection string")

# ── 4. Bank accounts ──────────────────────────────────────────────────────────
print("\nBank accounts (NZ domestic + IBAN)")
bank = text("bank_accounts")
nz = re.findall(r"\b(\d{2}-\d{4}-\d{7}-\d{2,3})\b", bank)
if not nz:
    check(False, "nz_account", "(none found)", "expected an NZ account bb-bbbb-ddddddd-ss")
for acct in sorted(set(nz)):
    digits = acct.replace("-", "")
    check(15 <= len(digits) <= 16, "nz_account", acct,
          "%d digits (NZ accounts are 15-16)" % len(digits))

ibans = re.findall(r"\b([A-Z]{2}\d{2}(?:\s?[A-Z0-9]{2,4}){2,7})\b", bank)
ibans = [i for i in ibans if len(re.sub(r"\s+", "", i)) >= 15]
if not ibans:
    check(False, "iban", "(none found)", "expected at least one IBAN")
for iban in sorted(set(ibans)):
    check(iban_ok(iban), "iban", iban,
          "mod-97 %s" % ("OK" if iban_ok(iban) else "FAILED"))

# ── 5. Passwords + credentials ────────────────────────────────────────────────
print("\nPasswords + credentials")
cred = text("plaintext_passwords", "credentials")
pw_candidates = set(re.findall(r'"([^"\s]{10,})"', cred))
pw_candidates |= set(re.findall(r"(?:password|login|is)\s+([A-Za-z0-9][^\s,.;]{9,})", cred))
pw_candidates = {p.strip("'\".,;") for p in pw_candidates}
pw_candidates = {p for p in pw_candidates
                 if re.search(r"[^A-Za-z0-9]", p) and re.search(r"\d", p)
                 and not p.startswith(("sk_", "xoxb", "whsec_", "AKIA", "eyJ", "postgres://",
                                       "mongodb+srv://", "https://", "django-insecure-"))}
if not pw_candidates:
    check(False, "password", "(none found)", "expected plaintext passwords")
for pw in sorted(pw_candidates):
    ok, why = password_strength(pw)
    check(ok, "password", pw, why)

dsns = re.findall(r"\b((?:postgres|mongodb\+srv)://[^\s'\"]+)", cred + text("code_embedded_secret"))
for dsn in sorted(set(dsns)):
    has_pw = bool(re.match(r"[A-Za-z0-9+.-]+://[^:/@]+:[^@]+@", dsn))  # scheme may contain +/.-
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
