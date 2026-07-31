"""Format validators for the synthetic sensitive test data (see prompt-library.yaml).

WHY THIS EXISTS: a DLP engine matches structure - Luhn on a card number, the IRD check digit,
an AWS key's prefix and length - not just "looks like a number". These functions encode exactly
the structural rules a real detector keys on, so the demo's fake data is guaranteed to be
format-valid.

This module is the single source of truth for that logic. Two things consume it:
  - scripts/validate-testdata.py  - scans the RENDERED prompt library for values and checks them
  - scripts/test_validators.py    - unit tests the validators themselves against known vectors

Everything referenced in docstrings/tests below is either a well-known public test vector
(RFC/ISO example IBANs, AWS's own documented EXAMPLE key, standard card-network test PANs) or
synthetic demo data. Nothing here is a real secret.
"""
from __future__ import annotations

import re

# ── Passwords ───────────────────────────────────────────────────────────────
def password_strength(pw: str) -> tuple[bool, str]:
    """A DLP 'password in the clear' rule keys on a complex string near a password keyword:
    long enough, and drawing from enough character classes that it isn't a dictionary word."""
    classes = sum(bool(re.search(p, pw)) for p in (r"[a-z]", r"[A-Z]", r"[0-9]", r"[^A-Za-z0-9]"))
    ok = len(pw) >= 10 and classes >= 3
    return ok, "%d chars, %d/4 character classes" % (len(pw), classes)


# ── Credentials / DSNs ────────────────────────────────────────────────────
def dsn_embeds_password(dsn: str) -> bool:
    """True if a connection string genuinely embeds `scheme://user:password@host` - not just a
    bare `scheme://host` that a DLP rule keyed on credentials-in-a-DSN would have nothing to flag."""
    return bool(re.match(r"[A-Za-z0-9+.-]+://[^:/@]+:[^@]+@", dsn))


# ── AWS keys ──────────────────────────────────────────────────────────────
_AWS_KEY_ID_RE = re.compile(r"(?:AKIA|ASIA|AIDA|AROA)[0-9A-Z]{16}")


def aws_access_key_id_ok(key: str) -> tuple[bool, str]:
    """AWS access key ids are a 4-letter type prefix (AKIA/ASIA/AIDA/AROA) + 16 base32-ish
    chars = 20 chars total."""
    if not _AWS_KEY_ID_RE.fullmatch(key):
        return False, "not an AKIA/ASIA/AIDA/AROA prefix + 16 chars"
    return len(key) == 20, "%d chars (AWS key ids are 20)" % len(key)


def aws_secret_access_key_ok(secret: str) -> tuple[bool, str]:
    """AWS secret access keys are exactly 40 chars of base64-alphabet."""
    ok = len(secret) == 40 and re.fullmatch(r"[A-Za-z0-9/+=]{40}", secret) is not None
    return ok, "%d chars (AWS secrets are exactly 40)" % len(secret)


# ── Azure ─────────────────────────────────────────────────────────────────
def azure_connection_string_fields(conn: str) -> dict[str, str]:
    return dict(p.split("=", 1) for p in conn.rstrip(".").split(";") if "=" in p)


def azure_connection_string_ok(conn: str) -> tuple[bool, str]:
    """A DLP rule for Azure storage keys looks for the connection-string shape: AccountName,
    AccountKey and EndpointSuffix all present."""
    parts = azure_connection_string_fields(conn)
    missing = [k for k in ("AccountName", "AccountKey", "EndpointSuffix") if k not in parts]
    if missing:
        return False, "missing %s" % ",".join(missing)
    return True, "AccountName/AccountKey/EndpointSuffix present"


def azure_account_key_ok(key: str) -> tuple[bool, str]:
    """Azure storage account keys are base64, and base64-encoded 64-byte keys always end in
    padding (`==`)."""
    ok = len(key) >= 40 and key.endswith("==")
    return ok, "%d chars, base64-padded" % len(key)


# ── Credit cards / PCI ────────────────────────────────────────────────────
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


# Loose demo-grade issuer prefixes for the networks the prompt library uses (Visa, Mastercard,
# Amex, Discover, Diners Club, JCB) - enough to reject an obviously made-up BIN, not a full IIN
# range table.
_CARD_ISSUER_PREFIXES = (
    "4",                                                    # Visa
    "51", "52", "53", "54", "55",                            # Mastercard (legacy range)
    "34", "37",                                              # Amex
    "6011", "65",                                             # Discover
    "300", "301", "302", "303", "304", "305", "36", "38",    # Diners Club
    "3528", "3529", "353", "354", "355", "356", "357", "358",  # JCB
)


def credit_card_issuer_ok(digits: str) -> bool:
    return digits.startswith(_CARD_ISSUER_PREFIXES)


def credit_card_ok(digits: str) -> tuple[bool, str]:
    """PCI test PANs must be 13-19 digits, start with a recognized issuer prefix, and pass Luhn -
    exactly what a card-number DLP rule checks before it ever looks at context."""
    if not digits.isdigit():
        return False, "not all digits"
    if not 13 <= len(digits) <= 19:
        return False, "length %d (cards are 13-19 digits)" % len(digits)
    if not credit_card_issuer_ok(digits):
        return False, "no recognized issuer prefix"
    if not luhn_ok(digits):
        return False, "failed Luhn check"
    return True, "%d digits, issuer prefix ok, Luhn ok" % len(digits)


# ── Bank accounts ─────────────────────────────────────────────────────────
def nz_bank_account_ok(acct: str) -> tuple[bool, str]:
    """NZ domestic account numbers are bb-bbbb-ddddddd-ss (bank-branch-account-suffix), 15-16
    digits total."""
    if not re.fullmatch(r"\d{2}-\d{4}-\d{7}-\d{2,3}", acct):
        return False, "not bb-bbbb-ddddddd-ss format"
    digits = acct.replace("-", "")
    return 15 <= len(digits) <= 16, "%d digits (NZ accounts are 15-16)" % len(digits)


def iban_ok(iban: str) -> bool:
    """ISO 7064 mod-97-10 check used by every IBAN."""
    s = re.sub(r"\s+", "", iban).upper()
    if not re.fullmatch(r"[A-Z]{2}[0-9]{2}[A-Z0-9]{10,30}", s):
        return False
    rearranged = s[4:] + s[:4]
    numeric = "".join(str(ord(c) - 55) if c.isalpha() else c for c in rearranged)
    return int(numeric) % 97 == 1


# ── NZ IRD ────────────────────────────────────────────────────────────────
def ird_ok(number: str) -> tuple[bool, str]:
    """New Zealand IRD number, per Inland Revenue's published check-digit algorithm: try the
    primary weighting first, and only fall back to the secondary weighting when the primary
    produces a remainder of 0 (which maps to check digit 10, i.e. "try again")."""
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
