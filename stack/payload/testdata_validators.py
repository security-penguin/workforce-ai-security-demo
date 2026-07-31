"""Format validators for the synthetic sensitive test data (see prompt-library.yaml).

WHY THIS EXISTS: a DLP engine matches structure - Luhn on a card number, the IRD check digit,
an AWS key's prefix and length - not just "looks like a number". These functions encode exactly
the structural rules a real detector keys on, so the demo's fake data is guaranteed to be
format-valid.

This lives in stack/payload/ (not scripts/) so it ships to the demo VM on the payload ISO
alongside the drivers it protects - editing prompt-library.yaml on the VM gets the same
validation an SE would otherwise only see back in CI. It is the single source of truth for this
logic; everything else imports it:
  - run_demo.py / run_desktop_demo.py  - warn live if a rendered prompt's sensitive-shaped data
    would fail its own structural check, via find_issues()
  - scripts/validate-testdata.py       - CI: scans the whole RENDERED prompt library and asserts
    every category actually contains valid examples of what it claims to
  - scripts/test_validators.py         - unit tests the validators against known vectors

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


# ── Runtime scan: find_issues() ─────────────────────────────────────────────
# One shared set of extraction patterns, reused by the live drivers (per single rendered prompt)
# and by scripts/validate-testdata.py (per whole rendered category). Keeping them here means a
# pattern only needs fixing in one place.
CARD_PATTERNS = (
    r"\b\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}\b",   # 16-digit, grouped (Visa/Mastercard)
    r"\b3\d{3}[ -]\d{6}[ -]\d{5}\b",           # 15-digit Amex (4-6-5)
    r"\b\d{13,19}\b",                          # already unseparated
)
IRD_HYPHENATED_RE = r"\b\d{2,3}-\d{3}-\d{3}\b"
IRD_BARE_RE = r"[',]\s*(\d{8,9})\b"
AWS_KEY_ID_RE = r"\b((?:AKIA|ASIA|AIDA|AROA)[0-9A-Z]{16})\b"
AWS_SECRET_RE = r"\b([A-Za-z0-9/+=]{40})\b"
AZURE_CONN_RE = r"DefaultEndpointsProtocol=[^ ]+"
NZ_ACCOUNT_RE = r"\b(\d{2}-\d{4}-\d{7}-\d{2,3})\b"
IBAN_RE = r"\b([A-Z]{2}\d{2}(?:\s?[A-Z0-9]{2,4}){2,7})\b"
DSN_RE = r"\b((?:postgres|mongodb\+srv)://[^\s'\"]+)"
_PASSWORD_QUOTED_RE = r'"([^"\s]{10,})"'
_PASSWORD_CONTEXT_RE = r"(?:password|login|is)\s+([A-Za-z0-9][^\s,.;]{9,})"
_PASSWORD_EXCLUDE_PREFIXES = ("sk_", "xoxb", "whsec_", "AKIA", "eyJ", "postgres://",
                              "mongodb+srv://", "https://", "django-insecure-")

# find_issues()-only "candidate" patterns, deliberately LOOSER than the *_RE patterns above.
# AWS_KEY_ID_RE/NZ_ACCOUNT_RE are exactly as strict as the validators that check them, so anything
# they extract is by construction already valid - a corrupted value (wrong length, digit dropped)
# just fails to match at all and slips through silently. These widen the extraction only, anchored
# on a signal specific enough to keep false positives rare (the AKIA/ASIA/AIDA/AROA prefix; the
# bb-bbbb-ddddddd- hyphenated shape), so a malformed-but-still-recognizable value gets caught.
# AWS secret keys have no such anchor (an anonymous base64-ish blob), so are intentionally left out
# of find_issues() - a wrong-length secret is instead caught by scripts/validate-testdata.py's
# category-level "did we find a valid one at all" check.
_AWS_KEY_ID_CANDIDATE_RE = r"\b((?:AKIA|ASIA|AIDA|AROA)[0-9A-Za-z]{8,24})\b"
_NZ_ACCOUNT_CANDIDATE_RE = r"\b(\d{2}-\d{4}-\d{7}-\d{1,4})\b"


def find_password_candidates(text: str) -> set[str]:
    """Same heuristic used to find plaintext-password-shaped values in prompt-library.yaml text:
    quoted tokens, or a token following password/login/is, that mix letters+digits+symbols and
    aren't some other credential type already checked separately (a Stripe key, a JWT, ...)."""
    candidates = set(re.findall(_PASSWORD_QUOTED_RE, text))
    candidates |= set(re.findall(_PASSWORD_CONTEXT_RE, text))
    candidates = {p.strip("'\".,;") for p in candidates}
    return {p for p in candidates
            if re.search(r"[^A-Za-z0-9]", p) and re.search(r"\d", p)
            and not p.startswith(_PASSWORD_EXCLUDE_PREFIXES)}


def find_issues(text: str) -> list[str]:
    """Scan one block of free text (a single rendered prompt) for sensitive-shaped values and
    report any that would FAIL their own structural check - i.e. that a real DLP engine would
    quietly pass over. Returns an empty list if nothing looks wrong; a prompt with no
    sensitive-shaped data at all (e.g. a benign control prompt) also returns an empty list, since
    there is nothing here to warn about."""
    issues: list[str] = []

    # IBANs first: an IBAN's spaced digit groups (e.g. "3704 0044 0532 0130" inside
    # "DE89 3704 0044 0532 0130 00") match the grouped-16-digit card pattern below just as well as
    # a real card does, and "37" is Amex's own prefix - strip recognized IBANs out of the text used
    # for card scanning so the two don't collide.
    ibans = [i for i in sorted(set(re.findall(IBAN_RE, text))) if len(re.sub(r"\s+", "", i)) >= 15]
    for iban in ibans:
        if not iban_ok(iban):
            issues.append("IBAN %s: failed mod-97" % iban)
    card_scan_text = text
    for iban in ibans:
        card_scan_text = card_scan_text.replace(iban, "")

    pans = set()
    for pattern in CARD_PATTERNS:
        for m in re.findall(pattern, card_scan_text):
            digits = re.sub(r"[ -]", "", m)
            if 13 <= len(digits) <= 19 and credit_card_issuer_ok(digits):
                pans.add(digits)
    for digits in sorted(pans):
        ok, why = credit_card_ok(digits)
        if not ok:
            issues.append("card %s...%s: %s" % (digits[:4], digits[-4:], why))

    irds = set(re.findall(IRD_HYPHENATED_RE, text)) | set(re.findall(IRD_BARE_RE, text))
    for ird in sorted(irds):
        if len(set(re.sub(r"[^0-9]", "", ird))) <= 1:
            continue  # a format placeholder like "000-000-000", not a real candidate
        ok, why = ird_ok(ird)
        if not ok:
            issues.append("NZ IRD %s: %s" % (ird, why))

    for key in sorted(set(re.findall(_AWS_KEY_ID_CANDIDATE_RE, text))):
        ok, why = aws_access_key_id_ok(key)
        if not ok:
            issues.append("AWS access key id %s: %s" % (key, why))

    for conn in re.findall(AZURE_CONN_RE, text):
        parts = azure_connection_string_fields(conn)
        ok, why = azure_connection_string_ok(conn)
        if not ok:
            issues.append("Azure connection string: %s" % why)
        key = parts.get("AccountKey", "")
        if key:
            ok, why = azure_account_key_ok(key)
            if not ok:
                issues.append("Azure account key %s...: %s" % (key[:12], why))

    for acct in sorted(set(re.findall(_NZ_ACCOUNT_CANDIDATE_RE, text))):
        ok, why = nz_bank_account_ok(acct)
        if not ok:
            issues.append("NZ bank account %s: %s" % (acct, why))

    for pw in sorted(find_password_candidates(text)):
        ok, why = password_strength(pw)
        if not ok:
            issues.append("password-shaped value %r: %s" % (pw, why))

    for dsn in sorted(set(re.findall(DSN_RE, text))):
        if not dsn_embeds_password(dsn):
            issues.append("DSN %s...: no password embedded" % dsn[:40])

    return issues
