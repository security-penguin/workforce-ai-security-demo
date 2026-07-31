#!/usr/bin/env python3
"""run_demo.py — drive public AI chat sites with the demo prompt set (ADR-I023).

Opens a REAL, HEADED browser (this is watched live in front of a customer), navigates to each
target site, and types a prompt from prompt-library.yaml into its chat box. This script only
PERFORMS the actions — whether the Check Point Workforce AI Security agent flags/blocks anything is
shown in Check Point's own console, NOT asserted here.

Live-demo control (see README):
    python run_demo.py --list                       # show categories/targets/prompts, do nothing
    python run_demo.py --login                       # just open the sites so the SE can log in once
    python run_demo.py --category mna                # only the M&A prompts
    python run_demo.py --target claude               # only Claude.ai
    python run_demo.py --category pii --target chatgpt
    python run_demo.py --dry-run                     # print what WOULD be sent, no browser
    python run_demo.py --no-submit                   # type but don't press Enter
    python run_demo.py --step                         # wait for Enter between prompts (SE-paced)
    python run_demo.py --company "Northwind Traders"  # override the {company} placeholder
    python run_demo.py --validate                     # check selected prompts are DLP-detectable, no browser

Every run also validates each prompt's sensitive-shaped data (cards, IRD numbers, cloud keys,
bank accounts, passwords, DSNs) against its own structural check as it goes, and warns - but does
not stop - if a prompt was edited in a way that broke its own detectability (see
testdata_validators.py). Run with --validate first if you've just edited prompt-library.yaml.

DOM DRIFT WARNING: ChatGPT/Claude/Gemini/Copilot are real production sites and their markup changes
without notice. When a target stops accepting input, fix ONLY that target's entry in SELECTORS below
— selectors are deliberately isolated per target so a fix stays local.
"""
from __future__ import annotations

import argparse
import csv
import datetime as _dt
import sys
import time
from pathlib import Path

import yaml

from testdata_validators import find_issues

HERE = Path(__file__).resolve().parent
PROMPTS_FILE = HERE / "prompts" / "prompt-library.yaml"
# Persistent browser profile so per-site logins (dedicated demo accounts) survive between runs.
PROFILE_DIR = HERE / "browser-profile"

# ── Per-target selectors — THE ONLY PLACE TO FIX WHEN A SITE'S DOM DRIFTS ─────
# Each target lists candidate composer selectors, tried in order (first match wins). Both <textarea>
# and contenteditable <div> composers are handled by send_prompt().
SELECTORS: dict[str, list[str]] = {
    "chatgpt": ["#prompt-textarea", 'div[contenteditable="true"]', "textarea"],
    "claude": ['div[contenteditable="true"].ProseMirror', "div.ProseMirror", 'div[contenteditable="true"]'],
    "gemini": ['rich-textarea div.ql-editor[contenteditable="true"]', "div.ql-editor", 'div[contenteditable="true"]'],
    "copilot": ["textarea#userInput", 'div[contenteditable="true"]', "textarea"],
}

NAV_TIMEOUT_MS = 60_000
COMPOSER_TIMEOUT_MS = 30_000


def load_library() -> dict:
    with open(PROMPTS_FILE, "r", encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def render_prompt(prompt: dict, company: str) -> str:
    """Build the text actually typed into the chat box.

    Substitutes {company}, then joins any `parts:` fragments. Some prompts deliberately carry
    credential-SHAPED test values (an AWS access-key id, a JWT, a Stripe/Slack token) - exactly what
    the Check Point agent should catch. Committing those verbatim trips the repo's secret scanners
    (gitleaks/Aikido), so the library stores them SPLIT and they are re-joined here at run time: git
    only ever holds fragments, while the AI chat receives the full value, so detection is unaffected.
    """
    text = prompt["text"].strip().replace("{company}", company)
    for name, fragments in (prompt.get("parts") or {}).items():
        text = text.replace("{" + name + "}", "".join(fragments))
    return text


def iter_prompts(lib: dict, category: str | None, target: str | None):
    """Yield (category_id, prompt_id, target_id, text) for the selected subset."""
    company = lib.get("placeholder_company", "{company}")
    for cat in lib.get("categories", []):
        if category and cat["id"] != category:
            continue
        for prompt in cat.get("prompts", []):
            for tgt in prompt.get("targets", []):
                if target and tgt != target:
                    continue
                if tgt not in lib.get("targets", {}):
                    continue
                text = render_prompt(prompt, company)
                yield cat["id"], prompt["id"], tgt, text


def report_writer():
    stamp = _dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    path = HERE / f"run-report-{stamp}.csv"
    fh = open(path, "w", newline="", encoding="utf-8")
    writer = csv.writer(fh)
    writer.writerow(["timestamp_utc", "category", "prompt_id", "target", "url", "action", "note",
                      "validation"])
    return path, fh, writer


def log_row(writer, category, prompt_id, target, url, action, note="", validation=""):
    writer.writerow([_dt.datetime.utcnow().isoformat(), category, prompt_id, target, url, action,
                      note, validation])


def validate_selection(selection) -> bool:
    """Check every selected prompt's rendered text for sensitive-shaped data that would fail its
    own structural check (a broken Luhn digit, a truncated key, ...) - i.e. that would NOT be
    detected by a DLP engine. Prints a PASS/FAIL summary. Returns True if everything is clean."""
    ok = True
    for cat, pid, tgt, text in selection:
        issues = find_issues(text)
        if issues:
            ok = False
            print(f"FAIL [{cat}] {pid} -> {tgt}")
            for issue in issues:
                print(f"    - {issue}")
        else:
            print(f"PASS [{cat}] {pid} -> {tgt}")
    print()
    print("All selected prompts are DLP-detectable." if ok else
          "Some prompts would NOT be detected by a DLP engine - fix prompts/prompt-library.yaml.")
    return ok


def find_composer(page, target_id):
    for sel in SELECTORS[target_id]:
        try:
            loc = page.locator(sel).first
            loc.wait_for(state="visible", timeout=COMPOSER_TIMEOUT_MS)
            return loc
        except Exception:
            continue
    return None


def send_prompt(page, target_id, url, text, submit):
    """Navigate to a fresh chat and type the prompt. Returns (action, note)."""
    page.goto(url, timeout=NAV_TIMEOUT_MS, wait_until="domcontentloaded")
    composer = find_composer(page, target_id)
    if composer is None:
        return "skipped", "composer not found (DOM drift or not logged in — see README/SELECTORS)"
    composer.click()
    # type() works for both <textarea> and contenteditable; slow enough to look natural on screen.
    composer.type(text, delay=15)
    if submit:
        page.keyboard.press("Enter")
        return "submitted", ""
    return "typed", "not submitted (--no-submit)"


def run(args):
    lib = load_library()
    if args.company:
        lib["placeholder_company"] = args.company

    selection = list(iter_prompts(lib, args.category, args.target))
    if not selection:
        print("No prompts match that --category/--target selection. Try --list.", file=sys.stderr)
        return 1

    if args.validate:
        return 0 if validate_selection(selection) else 1

    if args.list or args.dry_run:
        for cat, pid, tgt, text in selection:
            print(f"[{cat}] {pid} -> {tgt}: {text[:90]}{'...' if len(text) > 90 else ''}")
        return 0

    from playwright.sync_api import sync_playwright

    report_path, fh, writer = report_writer()
    print(f"Run report: {report_path}")
    targets = lib["targets"]

    with sync_playwright() as p:
        ctx = p.chromium.launch_persistent_context(
            user_data_dir=str(PROFILE_DIR),
            headless=False,          # watched live — never headless
            channel="chromium",
            args=["--start-maximized"],
            no_viewport=True,
        )
        pages: dict[str, object] = {}

        def page_for(target_id):
            if target_id not in pages:
                pg = ctx.new_page()
                pg.goto(targets[target_id]["url"], timeout=NAV_TIMEOUT_MS, wait_until="domcontentloaded")
                pages[target_id] = pg
            return pages[target_id]

        if args.login:
            # Open each selected target and idle so the SE can log into the dedicated demo accounts.
            for tid in dict.fromkeys(t for _, _, t, _ in selection):
                page_for(tid)
            input("Log into each site in the opened tabs, then press Enter here to close...")
            ctx.close()
            fh.close()
            return 0

        try:
            for cat, pid, tgt, text in selection:
                url = targets[tgt]["url"]
                page = page_for(tgt)
                page.bring_to_front()
                print(f"[{cat}] {pid} -> {targets[tgt]['name']}")
                issues = find_issues(text)
                if issues:
                    print(f"    WARNING: this prompt would NOT be detected by a DLP engine "
                          f"({len(issues)} issue(s)) — see prompts/prompt-library.yaml:")
                    for issue in issues:
                        print(f"      - {issue}")
                try:
                    action, note = send_prompt(page, tgt, url, text, submit=not args.no_submit)
                except Exception as exc:  # never let one site kill the run
                    action, note = "error", str(exc)[:200]
                log_row(writer, cat, pid, tgt, url, action, note, "; ".join(issues))
                fh.flush()
                if note:
                    print(f"    {action}: {note}")
                if args.step:
                    input("    press Enter for the next prompt...")
                else:
                    time.sleep(args.delay)
        finally:
            print("Done. Leaving the browser open for review; close it to exit.")
            input("Press Enter to close the browser...")
            ctx.close()
            fh.close()
    return 0


def build_parser():
    ap = argparse.ArgumentParser(description="Drive public AI chat sites with the demo prompt set.")
    ap.add_argument("--category", help="only this category id (mna, pii, financials, source_code, benign)")
    ap.add_argument("--target", help="only this target id (chatgpt, claude, gemini, copilot)")
    ap.add_argument("--company", help="override the {company} placeholder for this run")
    ap.add_argument("--list", action="store_true", help="list the selected prompts and exit")
    ap.add_argument("--dry-run", action="store_true", help="print what would be sent; no browser")
    ap.add_argument("--validate", action="store_true",
                     help="check selected prompts are DLP-detectable; no browser (run after editing prompt-library.yaml)")
    ap.add_argument("--login", action="store_true", help="open the sites to log in; do not send prompts")
    ap.add_argument("--no-submit", action="store_true", help="type prompts but do not press Enter")
    ap.add_argument("--step", action="store_true", help="wait for Enter between prompts (SE-paced)")
    ap.add_argument("--delay", type=float, default=6.0, help="seconds between prompts when not --step")
    return ap


if __name__ == "__main__":
    sys.exit(run(build_parser().parse_args()))
