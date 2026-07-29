# Workforce AI Security demo payload (Playwright)

The browser-automation payload that runs **on the demo VM** (copied to `C:\CheckPointDemo\` by
`Setup.ps1`). It drives public AI chat sites with a mix of sensitive and benign prompts so a customer
can watch the Check Point Workforce AI Security agent react **in Check Point's own console**.

> This script only **performs the actions** (navigates + types prompts). It makes **no claim** about
> what the Check Point agent detected or blocked — that is Check Point's console to show. The run
> report records only what this script did (prompt id, target, timestamp, action).

## Files

| File | Purpose |
|---|---|
| `prompts/prompt-library.yaml` | the prompt set — categories, targets, per-prompt target tags, the `{company}` placeholder |
| `run_demo.py` | headed Playwright driver; per-site selectors isolated in `SELECTORS` |
| `requirements.txt` | `playwright`, `PyYAML` |
| `Setup.ps1` | (one level up, on the CD) first-boot installer — copies this payload, installs the agent + Python/Playwright, registers the SE-triggered task |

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
python run_demo.py --category mna          # run just the M&A prompts
python run_demo.py --target claude --step  # one target, SE-paced (Enter between prompts)
python run_demo.py --no-submit             # type without sending (if the agent flags on submit)
```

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
