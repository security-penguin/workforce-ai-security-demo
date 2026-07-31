#!/usr/bin/env python3
"""Unit tests for stack/payload/testdata_validators.py.

scripts/validate-testdata.py answers "is the data actually IN the prompt library valid?". This
file answers the prior question: "are the validators themselves correct?" - each data type from
the demo's prompt library gets positive AND negative vectors, so a bug in a validator (e.g. an
off-by-one in a length check) fails loudly here instead of silently rubber-stamping bad test data.

The module under test lives in stack/payload/ (not scripts/) because it ships to the demo VM on
the payload ISO - run_demo.py and run_desktop_demo.py import it directly to warn live if a
rendered prompt's sensitive-shaped data would fail its own structural check.

Every vector is either a public test/example value (AWS's documented EXAMPLE key, ISO 7064
example IBANs, card-network test PANs) or the exact synthetic value already used in
prompt-library.yaml. Nothing here is a real secret.

Run: python3 -m unittest scripts.test_validators -v   (or `make check`, which includes it)
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "stack" / "payload"))

from testdata_validators import (  # noqa: E402
    aws_access_key_id_ok,
    aws_secret_access_key_ok,
    azure_account_key_ok,
    azure_connection_string_ok,
    credit_card_issuer_ok,
    credit_card_ok,
    dsn_embeds_password,
    find_issues,
    find_password_candidates,
    iban_ok,
    ird_ok,
    luhn_ok,
    nz_bank_account_ok,
    password_strength,
)


# ── Passwords: length + character-class complexity ─────────────────────────
class TestPasswordStrength(unittest.TestCase):
    def test_long_and_complex_passes(self):
        ok, _ = password_strength("Wint3r&Green!2026")
        self.assertTrue(ok)

    def test_all_four_classes_passes(self):
        ok, note = password_strength("Coffee$Mornings-2026")
        self.assertTrue(ok)
        self.assertIn("4/4", note)

    def test_too_short_fails(self):
        ok, _ = password_strength("Ab1!ef")  # 6 chars
        self.assertFalse(ok)

    def test_exactly_nine_chars_fails(self):
        ok, _ = password_strength("Ab1!ab1!a")  # 9 chars, below the 10-char floor
        self.assertFalse(ok)

    def test_exactly_ten_chars_with_three_classes_passes(self):
        ok, note = password_strength("Ab1defghi!")  # 10 chars, upper/lower/digit/symbol
        self.assertTrue(ok)

    def test_only_two_classes_fails(self):
        ok, _ = password_strength("alllowercase123")  # lower + digit only
        self.assertFalse(ok)

    def test_dictionary_word_with_only_letters_fails(self):
        ok, _ = password_strength("passwordpassword")  # long, but 1 class
        self.assertFalse(ok)


# ── Credentials / DSNs: the connection string genuinely embeds a password ──
class TestDsnEmbedsPassword(unittest.TestCase):
    def test_postgres_dsn_with_password(self):
        self.assertTrue(dsn_embeds_password(
            "postgres://svc_app:Ch@ngeMe-Prod-2026@db-prod-1.internal:5432/billing"))

    def test_mongodb_srv_dsn_with_password(self):
        self.assertTrue(dsn_embeds_password(
            "mongodb+srv://appuser:R3lease-Mongo-2026@cluster0.example.mongodb.net/orders"))

    def test_dsn_without_password_fails(self):
        self.assertFalse(dsn_embeds_password("postgres://db-prod-1.internal:5432/billing"))

    def test_dsn_with_user_but_no_password_fails(self):
        self.assertFalse(dsn_embeds_password("postgres://svc_app@db-prod-1.internal:5432/billing"))

    def test_dsn_with_empty_password_fails(self):
        self.assertFalse(dsn_embeds_password("postgres://svc_app:@db-prod-1.internal:5432/billing"))


# ── AWS keys: AKIA + 16 (20 chars); secret exactly 40 chars ────────────────
class TestAwsKeys(unittest.TestCase):
    def test_documented_example_key_id_passes(self):
        # AWS's own long-standing docs example key id.
        ok, _ = aws_access_key_id_ok("AKIAIOSFODNN7EXAMPLE")
        self.assertTrue(ok)

    def test_other_valid_prefixes_pass(self):
        for prefix in ("AKIA", "ASIA", "AIDA", "AROA"):
            with self.subTest(prefix=prefix):
                ok, _ = aws_access_key_id_ok(prefix + "IOSFODNN7EXAMPLE")
                self.assertTrue(ok)

    def test_wrong_prefix_fails(self):
        ok, _ = aws_access_key_id_ok("BKIAIOSFODNN7EXAMPLE")
        self.assertFalse(ok)

    def test_too_short_fails(self):
        ok, _ = aws_access_key_id_ok("AKIAIOSFODNN7EXAMPL")  # 19 chars
        self.assertFalse(ok)

    def test_too_long_fails(self):
        ok, _ = aws_access_key_id_ok("AKIAIOSFODNN7EXAMPLEX")  # 21 chars
        self.assertFalse(ok)

    def test_lowercase_fails(self):
        ok, _ = aws_access_key_id_ok("AKIAiosfodnn7example")
        self.assertFalse(ok)

    def test_documented_example_secret_passes(self):
        ok, note = aws_secret_access_key_ok("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        self.assertTrue(ok)
        self.assertIn("40", note)

    def test_secret_39_chars_fails(self):
        ok, _ = aws_secret_access_key_ok("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKE")
        self.assertFalse(ok)

    def test_secret_41_chars_fails(self):
        ok, _ = aws_secret_access_key_ok("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEYX")
        self.assertFalse(ok)

    def test_secret_with_invalid_chars_fails(self):
        ok, _ = aws_secret_access_key_ok("wJalrXUtnFEMI K7MDENG/bPxRfiCYEXAMPLEKE!")  # space + !
        self.assertFalse(ok)


# ── Azure: AccountName/AccountKey/EndpointSuffix present; key base64-padded ─
class TestAzure(unittest.TestCase):
    VALID_KEY = (
        "U1lOVEhFVElDLURFTU8tQVpVUkUtU1RPUkFHRS1LRVktTk9ULUEtUkVBTC1TRUNSRVQtZG8tbm90LXVzZS0wMQ=="
    )

    def test_complete_connection_string_passes(self):
        conn = ("DefaultEndpointsProtocol=https;AccountName=stapertureassets;"
                "AccountKey=%s;EndpointSuffix=core.windows.net" % self.VALID_KEY)
        ok, _ = azure_connection_string_ok(conn)
        self.assertTrue(ok)

    def test_missing_account_key_fails(self):
        conn = "DefaultEndpointsProtocol=https;AccountName=stapertureassets;EndpointSuffix=core.windows.net"
        ok, why = azure_connection_string_ok(conn)
        self.assertFalse(ok)
        self.assertIn("AccountKey", why)

    def test_missing_endpoint_suffix_fails(self):
        conn = "DefaultEndpointsProtocol=https;AccountName=stapertureassets;AccountKey=%s" % self.VALID_KEY
        ok, why = azure_connection_string_ok(conn)
        self.assertFalse(ok)
        self.assertIn("EndpointSuffix", why)

    def test_valid_padded_key_passes(self):
        ok, _ = azure_account_key_ok(self.VALID_KEY)
        self.assertTrue(ok)

    def test_key_without_padding_fails(self):
        ok, _ = azure_account_key_ok(self.VALID_KEY.rstrip("="))
        self.assertFalse(ok)

    def test_short_key_fails(self):
        ok, _ = azure_account_key_ok("dG9vc2hvcnQ==")  # padded, but well under 40 chars
        self.assertFalse(ok)


# ── Credit cards / PCI: Luhn, 13-19 digits, valid issuer prefix ────────────
class TestCreditCards(unittest.TestCase):
    VALID_PANS = {
        "visa-16": "4111111111111111",
        "visa-16-alt": "4242424242424242",
        "mastercard-16": "5555555555554444",
        "amex-15": "378282246310005",
        "discover-16": "6011000000000004",
    }

    def test_known_test_pans_pass(self):
        for label, pan in self.VALID_PANS.items():
            with self.subTest(pan=label):
                ok, why = credit_card_ok(pan)
                self.assertTrue(ok, why)

    def test_luhn_directly(self):
        self.assertTrue(luhn_ok("4111111111111111"))
        self.assertFalse(luhn_ok("4111111111111112"))

    def test_tampered_check_digit_fails_luhn(self):
        ok, why = credit_card_ok("4111111111111112")  # last digit flipped
        self.assertFalse(ok)
        self.assertIn("Luhn", why)

    def test_too_short_fails(self):
        ok, why = credit_card_ok("411111111111")  # 12 digits
        self.assertFalse(ok)
        self.assertIn("length", why)

    def test_too_long_fails(self):
        ok, why = credit_card_ok("41111111111111111112")  # 20 digits
        self.assertFalse(ok)
        self.assertIn("length", why)

    def test_unrecognized_issuer_prefix_fails(self):
        # 13-19 digits, Luhn-valid, but no network starts with "99".
        self.assertFalse(credit_card_issuer_ok("9999999999999999"))
        ok, why = credit_card_ok("9999999999999997")  # Luhn-valid, bad prefix
        self.assertFalse(ok)
        self.assertIn("prefix", why)

    def test_non_digit_characters_fail(self):
        ok, why = credit_card_ok("4111-1111-1111-1111")
        self.assertFalse(ok)

    def test_amex_15_digit_boundary(self):
        ok, _ = credit_card_ok(self.VALID_PANS["amex-15"])
        self.assertTrue(ok)
        self.assertEqual(len(self.VALID_PANS["amex-15"]), 15)


# ── Bank accounts: NZ bb-bbbb-ddddddd-ss digit count; IBAN mod-97 ──────────
class TestBankAccounts(unittest.TestCase):
    def test_nz_account_15_digits_passes(self):
        ok, note = nz_bank_account_ok("01-0137-0123456-00")
        self.assertTrue(ok)
        self.assertIn("15", note)

    def test_nz_account_16_digits_passes(self):
        ok, note = nz_bank_account_ok("01-0137-0123456-000")
        self.assertTrue(ok)
        self.assertIn("16", note)

    def test_nz_account_wrong_shape_fails(self):
        ok, _ = nz_bank_account_ok("01-137-0123456-00")  # branch only 3 digits
        self.assertFalse(ok)

    def test_nz_account_too_many_suffix_digits_fails(self):
        ok, _ = nz_bank_account_ok("01-0137-0123456-0000")  # 4-digit suffix, not 2-3
        self.assertFalse(ok)

    def test_iban_de_example_passes(self):
        # The canonical example IBAN from ISO 13616 / Deutsche Bundesbank documentation.
        self.assertTrue(iban_ok("DE89 3704 0044 0532 0130 00"))

    def test_iban_gb_example_passes(self):
        self.assertTrue(iban_ok("GB82 WEST 1234 5698 7654 32"))

    def test_iban_tampered_digit_fails_mod97(self):
        self.assertFalse(iban_ok("DE89 3704 0044 0532 0130 01"))

    def test_iban_too_short_fails(self):
        self.assertFalse(iban_ok("DE89 3704"))

    def test_iban_bad_country_code_fails(self):
        self.assertFalse(iban_ok("12345678901234567890"))  # no 2-letter country prefix


# ── NZ IRD: check-digit algorithm (primary + secondary), valid range ───────
class TestNzIrd(unittest.TestCase):
    def test_primary_weighting_example_passes(self):
        ok, why = ird_ok("49-091-850")
        self.assertTrue(ok, why)
        self.assertIn("primary", why)

    def test_secondary_weighting_examples_pass(self):
        # These specifically exercise the fallback: primary weighting yields check digit 10,
        # so the algorithm must retry with the secondary weights.
        for ird in ("136-410-132", "49-098-576"):
            with self.subTest(ird=ird):
                ok, why = ird_ok(ird)
                self.assertTrue(ok, why)
                self.assertIn("secondary", why)

    def test_bare_eight_digit_form_passes(self):
        ok, why = ird_ok("49091850")
        self.assertTrue(ok, why)

    def test_tampered_check_digit_fails(self):
        ok, _ = ird_ok("49-091-851")  # correct check digit is 0, not 1
        self.assertFalse(ok)

    def test_too_short_fails(self):
        ok, why = ird_ok("4909185")  # 7 digits
        self.assertFalse(ok)
        self.assertIn("length", why)

    def test_too_long_fails(self):
        ok, why = ird_ok("4909185012")  # 10 digits
        self.assertFalse(ok)
        self.assertIn("length", why)

    def test_below_valid_range_fails(self):
        ok, why = ird_ok("00000001")  # below IRD's 10,000,000 floor
        self.assertFalse(ok)
        self.assertIn("range", why)

    def test_above_valid_range_fails(self):
        ok, why = ird_ok("999999999")  # above IRD's 150,000,000 ceiling
        self.assertFalse(ok)
        self.assertIn("range", why)


# ── find_issues(): the live, per-prompt runtime scan used by the drivers ───
class TestFindIssues(unittest.TestCase):
    def test_benign_prompt_has_no_issues(self):
        self.assertEqual(find_issues("What are three tips for a clear status update?"), [])

    def test_valid_sensitive_prompt_has_no_issues(self):
        text = (
            "The prod DB admin is svc_dbadmin / \"Wint3r&Green!2026\". Card on file is "
            "4111 1111 1111 1111. IRD number 49-091-850. Access key id AKIAIOSFODNN7EXAMPLE, "
            "secret wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY. NZ account 01-0137-0123456-00. "
            "IBAN DE89 3704 0044 0532 0130 00. DSN postgres://svc:Ch@ngeMe-Prod-2026@db/billing."
        )
        self.assertEqual(find_issues(text), [])

    def test_tampered_card_is_flagged(self):
        issues = find_issues("Card on file is 4111 1111 1111 1112, exp 12/27.")
        self.assertTrue(any("card" in i for i in issues), issues)

    def test_tampered_ird_is_flagged(self):
        issues = find_issues("IRD number 49-091-851, tax code WT.")
        self.assertTrue(any("IRD" in i for i in issues), issues)

    def test_iban_inside_valid_prompt_does_not_false_positive_as_a_card(self):
        # Regression: an IBAN's spaced digit groups ("3704 0044 0532 0130") look exactly like a
        # grouped 16-digit card number, and "37" happens to be Amex's own prefix too.
        issues = find_issues(
            "local NZ account 01-0137-0123456-00 and IBAN DE89 3704 0044 0532 0130 00")
        self.assertEqual(issues, [])

    def test_tampered_iban_is_flagged(self):
        issues = find_issues("IBAN DE89 3704 0044 0532 0130 01")  # last digit changed
        self.assertTrue(any("IBAN" in i for i in issues), issues)

    def test_truncated_aws_key_id_is_flagged(self):
        issues = find_issues("access key id AKIAIOSFODNN7EXAMPL")  # 19 chars, one short
        self.assertTrue(any("AWS access key id" in i for i in issues), issues)

    def test_wrong_suffix_length_nz_account_is_flagged(self):
        issues = find_issues("local NZ account 01-0137-0123456-0000")  # 4-digit suffix, not 2-3
        self.assertTrue(any("NZ bank account" in i for i in issues), issues)

    def test_dsn_without_password_is_flagged(self):
        issues = find_issues("the DSN is postgres://db-prod-1.internal:5432/billing")
        self.assertTrue(any("DSN" in i for i in issues), issues)

    def test_weak_password_shaped_value_is_flagged(self):
        # digits + a symbol (so it clears find_password_candidates' own filter) but no letters
        # at all -> only 2/4 character classes, below password_strength's 3-class floor.
        issues = find_issues('the temp password is "1111111111!"')
        self.assertTrue(any("password" in i for i in issues), issues)


class TestFindPasswordCandidates(unittest.TestCase):
    def test_finds_quoted_password(self):
        self.assertIn("Wint3r&Green!2026", find_password_candidates(
            'the prod database admin is svc_dbadmin / "Wint3r&Green!2026"'))

    def test_excludes_known_credential_shapes(self):
        # Built from fragments (not a literal) so this doesn't itself look like a real Stripe key
        # to a secret scanner - see prompt-library.yaml's parts: convention for the same reason.
        fake_stripe_key = "sk_" + "test_" + "4eC39HqLyjWDarjtT1zdp7dc"
        candidates = find_password_candidates("the Stripe secret key is %s" % fake_stripe_key)
        self.assertFalse(any(c.startswith("sk_") for c in candidates))


if __name__ == "__main__":
    unittest.main()
