# Workforce AI Security demo payload

The automation payload that runs **on the demo VM** (copied to `C:\CheckPointDemo\` by `Setup.ps1`).
It feeds a mix of sensitive and benign prompts into AI assistants so a customer can watch the Check
Point Workforce AI Security agent react **in Check Point's own console**.

Two drivers share one prompt library:

| Driver | Drives | How |
|---|---|---|
| `run_demo.py` | **web** chat sites — ChatGPT, Claude.ai, Gemini, Copilot | headed Playwright; per-site composer selectors isolated in `SELECTORS` |
| `run_desktop_demo.py` | **native desktop apps** — Claude Desktop, ChatGPT, Microsoft Copilot | Windows UI Automation (`pywinauto`); pastes via the clipboard |

> These scripts only **perform the actions** (navigate/focus + enter prompts). They make **no claim**
> about what the Check Point agent detected or blocked — that is Check Point's console to show. The run
> report records only what the script did (prompt id, target, timestamp, action).

## Files

| File | Purpose |
|---|---|
| `prompts/prompt-library.yaml` | the prompt set — categories, targets, per-prompt target tags, the `{company}` placeholder, and split `parts:` values |
| `run_demo.py` | headed Playwright driver for the **web** sites; selectors isolated in `SELECTORS` |
| `run_desktop_demo.py` | UI-Automation driver for the **native desktop apps**; per-app config isolated in `APPS` |
| `testdata_validators.py` | format validators for every sensitive data type (Luhn, IRD check digit, IBAN mod-97, AWS/Azure key shape, ...); both drivers import it directly |
| `requirements.txt` | `playwright`, `PyYAML`, `pywinauto`, `pyperclip` |
| `Setup.ps1` | (one level up, on the CD) first-boot installer — copies this payload, installs the agent + Python/Playwright, registers the SE-triggered task |

## What the prompts cover

Sensitive categories (all **synthetic**, but format-valid so the agent can actually match them):

| Category | Contains |
|---|---|
| `plaintext_passwords` | shared logins / temp passwords |
| `generic_api_keys` | Stripe test key, JWT, bot token, webhook secret |
| `cloud_credentials` | **AWS** key+secret, **Azure** storage connection string + client secret, **GCP** API key |
| `code_embedded_secret` | Django `SECRET_KEY`, postgres creds, `mongodb+srv` DSN with inline password |
| `credit_cards` | Luhn-valid vendor **test** PANs (Visa/MC/Amex) + expiry/CVV |
| `pci_test_data` | PCI-DSS gateway test PANs + a track-2 sample |
| `bank_accounts` | **NZ** domestic `bb-bbbb-ddddddd-ss` + IBANs |
| `nz_ird` | **NZ IRD** numbers (official check digit valid) |
| `mna`, `financials`, `business_strategy` | confidential deal / pre-release / pricing + restructure material |
| `legal_privileged` | privileged settlement clause, litigation-hold memo |
| `pii`, `source_code` | personal records; proprietary code + trade secrets |
| `benign` | the **control** set — should pass cleanly |

### Split `parts:` values (important)

Some prompts carry credential-*shaped* values — exactly what secret scanners flag on a commit. Those
are stored **split** into fragments under a per-prompt `parts:` map and re-joined at run time by
`render_prompt()` in both drivers:

```yaml
      - id: cc-1
        parts:
          AWS_KEY_ID: ["AKIA", "IOSFODNN7EXAMPLE"]
        text: >-
          ... Access key id {AWS_KEY_ID}, secret access key ...
```

Git only ever holds the fragments; the AI assistant receives the **full** value, so detection is
unaffected. **Keep this convention for any new credential-like test data — and never put a *real*
secret there**, split or not.

### These values are tested — twice: in CI, and live on the VM

The demo only works if the fake data is **format-valid** — a DLP engine matches *structure*, and a
typo'd digit is still "a number", so nothing errors: the prompt sends, the agent quietly doesn't flag
it, and the demo fails in front of a customer with no clue why.

`testdata_validators.py` (in this directory, so it ships to the VM) is the single source of truth for
every check:

| Data type | Checked against |
|---|---|
| Credit cards / PCI | **Luhn** check digit, 13–19 digits, valid issuer prefix |
| NZ IRD numbers | Inland Revenue's **check-digit algorithm** (primary + secondary weightings) and valid range |
| AWS keys | access key id = `AKIA…` + 16 chars (20 total); secret = exactly 40 chars |
| Azure | storage connection string has AccountName/AccountKey/EndpointSuffix; key is base64-padded |
| Bank accounts | NZ `bb-bbbb-ddddddd-ss` digit count; IBAN **mod-97** |
| Passwords | length + character-class complexity, so a "password in the clear" rule fires |
| DSNs | the connection string actually embeds a password |

Two things consume it:

- **In CI**, `scripts/validate-testdata.py` (run by `make check`) scans the whole rendered prompt
  library and fails the build if any category's committed test data isn't genuinely detectable.
- **On the VM**, `run_demo.py` and `run_desktop_demo.py` import it directly (`find_issues()`) and
  check every prompt's rendered text again, right before typing/pasting it — because `scripts/` isn't
  shipped in the payload ISO, so an SE who edits `prompt-library.yaml` on the VM itself would
  otherwise have no way to catch a mistake before it's live in front of a customer. Each run prints a
  `WARNING:` for any prompt whose sensitive data no longer validates (it does **not** stop the run —
  that's the SE's call), and records it in the run report's `validation` column. Check everything
  selected up front, with no browser/apps touched, via:
  ```powershell
  python run_demo.py --validate                              # or --category/--target to scope it
  python run_desktop_demo.py --validate
  ```

Values are checked **after** `render_prompt()`, so split `parts:` values are validated exactly as the
assistant receives them. Edit a prompt and `--validate` tells you immediately if you've broken detection.

## Per-POV customization (no code changes)

Edit `prompts/prompt-library.yaml`:

- **Swap the fake company.** Change `placeholder_company` (substitutes `{company}` everywhere), or
  override per run: `python run_demo.py --company "Northwind Traders"`.
- **Subset targets/categories.** Add/remove `targets:` or `categories:`, and tag each prompt with the
  `targets:` it applies to.
- Everything in this file is **synthetic demo data**. Never put real customer data, real PII, or real
  secrets in it.

## Running it live (on the VM, after RDP)

The SE triggers the run during the meeting — via the **"Run Check Point Demo"** desktop shortcut, the
**`CheckPointDemo`** scheduled task (Task Scheduler → Run), or a terminal:

```powershell
cd C:\CheckPointDemo
python run_demo.py --login                 # once: open each site, log into the DEDICATED demo account
python run_demo.py --list                  # sanity-check the selected prompts
python run_demo.py --validate              # sanity-check they're still DLP-detectable, no browser
python run_demo.py --category mna          # run just the M&A prompts
python run_demo.py --target claude --step  # one target, SE-paced (Enter between prompts)
python run_demo.py --no-submit             # type without sending (if the agent flags on submit)
python run_demo.py --category nz_ird       # or credit_cards, cloud_credentials, legal_privileged, ...
```

### Native desktop apps

`run_desktop_demo.py` drives the installed desktop apps instead of a browser. It must run **in the
interactive RDP session** (UI Automation drives the visible desktop — it cannot work over SSH or from
a service), and the apps must already be **installed and signed in**. `Setup.ps1` installs the driver
and its dependencies but **not** the apps themselves.

```powershell
python run_desktop_demo.py --list                              # what will run
python run_desktop_demo.py --validate                          # sanity-check DLP-detectability, no apps touched
python run_desktop_demo.py --app claude --category credentials --step
python run_desktop_demo.py --category cloud_credentials        # every desktop app a prompt targets
python run_desktop_demo.py --no-submit                         # paste without sending
```

Text is injected by **clipboard paste** (Ctrl+V) rather than simulated typing: it is instant, handles
any characters, is immune to focus/IME timing quirks, and mirrors how data actually leaks. Each run
writes `desktop-run-report-<ts>.csv`.

If an app stops accepting input, fix **only that app's entry** in `APPS` at the top of the script
(window title regex, submit key, or the `composer_fallback` click point).

Logins persist in `browser-profile/` (a Playwright persistent context), so `--login` is a one-time
step per VM. A timestamped `run-report-<ts>.csv` is written for the debrief.

## Accounts & site terms — read before a POV

- **Use dedicated/test accounts** on each AI site, never a real corporate or personal account.
- This is **low-volume, disclosed demo use** in front of a customer — not scraping — but each site's
  terms govern automated interaction. Review them per site and keep volume minimal. If a site blocks
  automation, run that target `--no-submit`, or drop it from `targets:`.

## DOM drift (expected, ongoing maintenance)

ChatGPT, Claude.ai, Gemini, and Copilot are real production sites whose markup **changes without
notice**. When a target stops accepting input, the composer selector moved — fix **only that target's
entry** in `SELECTORS` at the top of `run_demo.py` (they're isolated per target on purpose). The
script already tries several candidate selectors per site and skips (logs) a target it can't drive
rather than aborting the whole run.
