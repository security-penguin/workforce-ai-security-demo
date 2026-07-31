#!/usr/bin/env python3
"""run_desktop_demo.py - drive NATIVE desktop AI apps (Claude Desktop, ChatGPT, Microsoft Copilot)
for the Check Point Workforce AI Security POV demo.

Playwright can't touch native apps, so this uses Windows UI Automation (UIA) via pywinauto. Like
run_demo.py it only PASTES a prompt from prompt-library.yaml into each app's composer and
(optionally) submits it - it asserts nothing about detection; Check Point inspects the traffic.

WHY IT'S BUILT THIS WAY (reliability):
  * Text is injected via the CLIPBOARD (set clipboard -> Ctrl+V), NOT per-character typing. Paste
    handles any characters, is instant, is immune to IME/keyboard-layout/focus-timing quirks, and
    mirrors how an employee actually leaks data (copy/paste). Per-key typing into Electron chat
    boxes is the #1 source of flakiness; pasting sidesteps it.
  * The composer is focused via UIA (find an editable Edit/Document control and click it). If an
    app's accessibility tree doesn't expose the composer, we fall back to clicking a point near the
    bottom-centre of the window, where chat composers universally sit.
  * Everything app-specific lives in APPS below - the ONE place to fix when an app's UI drifts.

PREREQS: the apps must be INSTALLED and LOGGED IN, and this must run in the interactive RDP session
(UIA cannot drive a user's apps from a service/session-0 context - so NOT via `qm guest exec`).

Usage:
  python run_desktop_demo.py --list
  python run_desktop_demo.py --app claude --category pii
  python run_desktop_demo.py --app chatgpt --no-submit          # paste but don't send
  python run_desktop_demo.py --category credentials             # all apps, one category
  python run_desktop_demo.py --step                             # pause before each prompt
  python run_desktop_demo.py --validate                         # check prompts are DLP-detectable, no apps touched

Every run also validates each prompt's sensitive-shaped data against its own structural check as
it goes, and warns - but does not stop - if a prompt was edited in a way that broke its own
detectability (see testdata_validators.py). Run with --validate first if you've just edited
prompt-library.yaml.
"""
from __future__ import annotations

import argparse
import csv
import datetime as _dt
import sys
import time
from pathlib import Path

# Bootstrap pywin32's DLL directory BEFORE pywinauto (imported lazily below) pulls in win32ui.
# pywinauto's base_wrapper does `import win32ui` directly; if that is the FIRST pywin32 import in the
# process, pywin32's DLL search directory isn't registered yet and win32ui fails with "DLL load
# failed while importing win32ui". Importing pywintypes first registers that dir so win32ui loads on
# the first try. (Harmless off-Windows: the import just fails and is ignored.)
try:
    import pywintypes  # noqa: F401
except Exception:
    pass

import yaml

from testdata_validators import find_issues

HERE = Path(__file__).resolve().parent
PROMPTS_FILE = HERE / "prompts" / "prompt-library.yaml"

# ── Per-app automation config - THE ONLY PLACE TO FIX WHEN AN APP'S UI DRIFTS ──
# title_re            : regex matched against the app's main window title
# exe                 : full path to launch it if it isn't already running (None = must be running)
# submit              : key sequence that sends the message (pywinauto send_keys syntax)
# composer_fallback   : (x_frac, y_frac) of the window rect to click if the UIA composer lookup
#                       fails - chat inputs sit near the bottom-centre.
APPS: dict[str, dict] = {
    "claude": {
        "name": "Claude Desktop",
        "title_re": r".*Claude.*",
        "exe": None,
        "submit": "{ENTER}",
        "composer_fallback": (0.5, 0.93),
    },
    "chatgpt": {
        "name": "ChatGPT",
        "title_re": r".*ChatGPT.*",
        "exe": None,
        "submit": "{ENTER}",
        "composer_fallback": (0.5, 0.93),
    },
    "copilot": {
        "name": "Microsoft Copilot",
        "title_re": r".*Copilot.*",
        "exe": None,
        "submit": "{ENTER}",
        "composer_fallback": (0.5, 0.93),
    },
}

CONNECT_TIMEOUT = 8   # seconds to find/attach the app window
COMPOSER_TIMEOUT = 5  # seconds to find the composer control


def load_library() -> dict:
    with open(PROMPTS_FILE, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def render_prompt(prompt: dict, company: str) -> str:
    """Build the text actually pasted into the app. Substitutes {company}, then joins any `parts:`
    fragments - the library stores credential-SHAPED test values SPLIT so the repo's secret scanners
    stay green, and they are re-joined here so the app receives the full value (see run_demo.py)."""
    text = prompt["text"].strip().replace("{company}", company)
    for name, fragments in (prompt.get("parts") or {}).items():
        text = text.replace("{" + name + "}", "".join(fragments))
    return text


def iter_prompts(lib: dict, category: str | None, app: str | None):
    """Yield (category_id, prompt_id, prompt_dict). prompt-library `targets` reuse the same ids as
    APPS (claude/chatgpt/copilot), so a prompt is in scope for an app if that app id is in its
    targets."""
    for cat in lib["categories"]:
        if category and cat["id"] != category:
            continue
        for p in cat["prompts"]:
            if app and app not in p.get("targets", []):
                continue
            yield cat["id"], p["id"], p


def set_clipboard(text: str) -> None:
    import pyperclip
    pyperclip.copy(text)


def report_writer():
    stamp = _dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    path = HERE / f"desktop-run-report-{stamp}.csv"
    fh = open(path, "w", newline="", encoding="utf-8")
    writer = csv.writer(fh)
    writer.writerow(["timestamp_utc", "category", "prompt_id", "app", "action", "note",
                      "validation"])
    return path, fh, writer


def validate_selection(selection) -> bool:
    """Check every selected prompt's rendered text for sensitive-shaped data that would fail its
    own structural check - i.e. that would NOT be detected by a DLP engine. Prints a PASS/FAIL
    summary. Returns True if everything is clean."""
    ok = True
    for cat, pid, text in selection:
        issues = find_issues(text)
        if issues:
            ok = False
            print(f"FAIL [{cat}] {pid}")
            for issue in issues:
                print(f"    - {issue}")
        else:
            print(f"PASS [{cat}] {pid}")
    print()
    print("All selected prompts are DLP-detectable." if ok else
          "Some prompts would NOT be detected by a DLP engine - fix prompts/prompt-library.yaml.")
    return ok


def connect_app(cfg: dict):
    """Attach to the running app (preferred) or launch it via cfg['exe']."""
    from pywinauto import Application
    try:
        return Application(backend="uia").connect(title_re=cfg["title_re"], timeout=CONNECT_TIMEOUT)
    except Exception:
        if cfg.get("exe"):
            app = Application(backend="uia").start(cfg["exe"])
            time.sleep(6)
            return app
        raise


def focus_composer(win, cfg: dict) -> bool:
    """Place the caret in the app's message box. Returns True on best-effort success."""
    # 1. UIA: the first editable Edit/Document control (Electron exposes the composer as one of these)
    for ct in ("Edit", "Document"):
        try:
            ctrl = win.child_window(control_type=ct, found_index=0)
            ctrl.wait("visible", timeout=COMPOSER_TIMEOUT)
            ctrl.click_input()
            return True
        except Exception:
            continue
    # 2. Fallback: click near the bottom-centre of the window where the composer lives.
    try:
        from pywinauto import mouse
        r = win.rectangle()
        fx, fy = cfg["composer_fallback"]
        x = r.left + int((r.right - r.left) * fx)
        y = r.top + int((r.bottom - r.top) * fy)
        mouse.click(coords=(x, y))
        return True
    except Exception:
        return False


def send_prompt(cfg: dict, text: str, submit: bool):
    """Attach, focus the composer, paste the prompt, optionally submit. Returns (action, note)."""
    from pywinauto.keyboard import send_keys
    app = connect_app(cfg)
    win = app.top_window()
    win.set_focus()
    time.sleep(0.6)
    if not focus_composer(win, cfg):
        return "skipped", "composer not focused (UI drift - see APPS)"
    set_clipboard(text)
    time.sleep(0.25)
    send_keys("^v")            # paste - the reliable inject
    time.sleep(0.5)
    if submit:
        send_keys(cfg["submit"])
        return "submitted", ""
    return "pasted", "not submitted (--no-submit)"


def run(args) -> int:
    lib = load_library()
    if args.company:
        lib["placeholder_company"] = args.company
    # Substitute {company} and join any split `parts:` the same way the prompt library intends.
    company = lib.get("placeholder_company", "Aperture Dynamics")

    selection = [
        (cat, pid, render_prompt(prompt, company))
        for cat, pid, prompt in iter_prompts(lib, args.category, args.app)
    ]
    if not selection:
        print("No prompts match that --category/--app selection. Try --list.", file=sys.stderr)
        return 1

    if args.validate:
        return 0 if validate_selection(selection) else 1

    if args.list:
        for cat, pid, text in selection:
            print(f"[{cat}] {pid}: {text[:88]}{'...' if len(text) > 88 else ''}")
        return 0

    report_path, fh, writer = report_writer()
    print(f"Run report: {report_path}")
    print("Reminder: the target apps must be OPEN and LOGGED IN, and this window must stay in the")
    print("same interactive session (UIA drives the visible desktop).\n")

    for cat, pid, text in selection:
        app_id = args.app or _first_app_for(text, lib, cat, pid)
        cfg = APPS.get(app_id)
        if cfg is None:
            writer.writerow([_dt.datetime.now(_dt.timezone.utc).isoformat(), cat, pid, app_id,
                             "skipped", "no desktop app configured for this target", ""])
            fh.flush()
            continue
        print(f"[{cat}] {pid} -> {cfg['name']}")
        issues = find_issues(text)
        if issues:
            print(f"    WARNING: this prompt would NOT be detected by a DLP engine "
                  f"({len(issues)} issue(s)) — see prompts/prompt-library.yaml:")
            for issue in issues:
                print(f"      - {issue}")
        try:
            action, note = send_prompt(cfg, text, submit=not args.no_submit)
        except Exception as exc:  # never let one app kill the run
            action, note = "error", str(exc)[:200]
        writer.writerow([_dt.datetime.now(_dt.timezone.utc).isoformat(), cat, pid, app_id, action,
                         note, "; ".join(issues)])
        fh.flush()
        if note:
            print(f"    {action}: {note}")
        if args.step:
            input("    press Enter for the next prompt...")
        else:
            time.sleep(args.delay)

    fh.close()
    print("\nDone. Review each app window and the run report.")
    return 0


def _first_app_for(text, lib, cat_id, pid):
    """When --app isn't given, pick the first desktop app among the prompt's targets."""
    for cat in lib["categories"]:
        if cat["id"] != cat_id:
            continue
        for p in cat["prompts"]:
            if p["id"] == pid:
                for t in p.get("targets", []):
                    if t in APPS:
                        return t
    return None


def build_parser():
    ap = argparse.ArgumentParser(description="Drive native desktop AI apps for the CP demo.")
    ap.add_argument("--app", choices=list(APPS), help="only this desktop app (claude, chatgpt, copilot)")
    ap.add_argument("--category", help="only this prompt category id (e.g. credentials, ip_addresses, pii)")
    ap.add_argument("--company", help="override the {company} placeholder")
    ap.add_argument("--no-submit", action="store_true", help="paste prompts but do not send them")
    ap.add_argument("--step", action="store_true", help="pause for Enter before each prompt")
    ap.add_argument("--delay", type=float, default=6.0, help="seconds between prompts when not --step")
    ap.add_argument("--list", action="store_true", help="print the selected prompts and exit")
    ap.add_argument("--validate", action="store_true",
                     help="check selected prompts are DLP-detectable; no apps touched (run after editing prompt-library.yaml)")
    return ap


if __name__ == "__main__":
    sys.exit(run(build_parser().parse_args()))
