#!/usr/bin/env python3
"""Playwright-UI-Check für das HA-Backup-Server-Dashboard.

Prüft Login, Dashboard-Inhalte, Zugangsdaten-Karte, Einstellungsbereich,
Überläufe (Mobile 320–430 px, Tablet 768 px, Desktop 1024–1920 px), Touch-Ziele,
Input-Schriftgrößen, PWA-Bausteine, Service Worker und Offline-Verhalten
(über localhost/127.0.0.1) und erzeugt Screenshots.

Aufruf:
  python3 harness/ui_check.py --url http://127.0.0.1:8099 --user admin --password '…'
  python3 harness/ui_check.py --url http://localhost:18080 --user admin --password '…' \
      --screenshots-dir docs --expect-ip 10.120.1.145
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from urllib.parse import urlparse

from playwright.sync_api import sync_playwright

MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
TABLET_WIDTHS = [768]
DESKTOP_WIDTHS = [1024, 1280, 1440, 1920]

OVERFLOW_JS = """
() => {
  const w = window.innerWidth;
  const doc = document.documentElement;
  const body = document.body;
  window.scrollTo(200, 0);
  const scrollX = window.scrollX;
  window.scrollTo(0, 0);
  const bad = [];
  const els = document.querySelectorAll('button, input, select, textarea, a, h1, h2, h3, p, code, dl, dt, dd, .card, .chip, .backup-item, .share-value, .banner, .status-age, .big-number, .tab, .tabs, .cred-block, .cred-row, .cred-value, .settings-card, .settings-layout, .page-head, .form-grid, .info-list, .alert, .alert-body, .confirm-box, .overlay-card');
  for (const el of els) {
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden') continue;
    const rect = el.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) continue;
    if (rect.right > w + 1 || rect.left < -1) {
      bad.push({tag: el.tagName.toLowerCase(), cls: el.className || '', text: (el.textContent || '').trim().slice(0, 50), left: Math.round(rect.left), right: Math.round(rect.right)});
    }
  }
  return {
    innerWidth: w,
    docScrollWidth: doc.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollX,
    overflowXClip: styleValue(doc, 'overflow-x'),
    overscroll: styleValue(body, 'overscroll-behavior-x'),
    bad: bad.slice(0, 8),
  };
  function styleValue(el, prop) { return getComputedStyle(el)[prop] || ''; }
}
"""

CONTROLS_JS = """
() => {
  const out = {inputsBad: [], buttonsSmall: [], controls: []};
  for (const el of document.querySelectorAll('input, select, textarea')) {
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden') continue;
    const fs = parseFloat(style.fontSize);
    if (fs < 16) out.inputsBad.push({tag: el.tagName.toLowerCase(), id: el.id, fontSize: fs});
  }
  for (const el of document.querySelectorAll('button, input[type=submit], .btn')) {
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden') continue;
    const rect = el.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) continue;
    out.controls.push({tag: el.tagName.toLowerCase(), id: el.id || '', text: (el.textContent || '').trim().slice(0, 30), h: Math.round(rect.height), w: Math.round(rect.width)});
    if (rect.height < 39.5) out.buttonsSmall.push({tag: el.tagName.toLowerCase(), id: el.id || '', text: (el.textContent || '').trim().slice(0, 30), h: Math.round(rect.height)});
  }
  return out;
}
"""


class Checker:
    def __init__(self, url: str, user: str, password: str, screenshots_dir: Path | None):
        self.url = url.rstrip("/")
        self.user = user
        self.password = password
        self.screenshots_dir = screenshots_dir
        self.failures: list[str] = []
        self.passes = 0
        self.console_errors: list[str] = []
        self.page_errors: list[str] = []
        self.failed_requests: list[str] = []
        self.offline_expected = False

    def ok(self, name: str) -> None:
        self.passes += 1
        print(f"PASS: {name}")

    def fail(self, name: str, detail: str = "") -> None:
        self.failures.append(f"{name}: {detail}" if detail else name)
        print(f"FAIL: {name}{(' – ' + detail) if detail else ''}")

    def expect(self, name: str, condition: bool, detail: str = "") -> None:
        self.ok(name) if condition else self.fail(name, detail)


def check_overflow(page, width: int, label: str, c: Checker) -> None:
    page.set_viewport_size({"width": width, "height": 900})
    page.wait_for_timeout(160)
    data = page.evaluate(OVERFLOW_JS)
    problems = []
    if data["docScrollWidth"] > data["innerWidth"] + 1:
        problems.append(f"documentElement.scrollWidth={data['docScrollWidth']}")
    if data["bodyScrollWidth"] > data["innerWidth"] + 1:
        problems.append(f"body.scrollWidth={data['bodyScrollWidth']}")
    if data["scrollX"] != 0:
        problems.append(f"scrollX={data['scrollX']}")
    if data["bad"]:
        problems.append(f"überlaufende Elemente={json.dumps(data['bad'], ensure_ascii=False)}")
    if data["overflowXClip"] != "clip":
        problems.append(f"overflow-x={data['overflowXClip']}")
    if data["overscroll"] != "none":
        problems.append(f"overscroll-behavior-x={data['overscroll']}")
    c.expect(f"{label} {width}px: kein horizontales Scrollen", not problems, "; ".join(problems))


def check_controls(page, width: int, label: str, c: Checker) -> None:
    page.set_viewport_size({"width": width, "height": 844})
    page.wait_for_timeout(140)
    ctrl = page.evaluate(CONTROLS_JS)
    c.expect(f"{label} {width}px: Inputs ≥ 16px", not ctrl["inputsBad"], json.dumps(ctrl["inputsBad"]))
    c.expect(f"{label} {width}px: Touch-Ziele ≥ 40px", not ctrl["buttonsSmall"], json.dumps(ctrl["buttonsSmall"]))


def run(args: argparse.Namespace) -> int:
    c = Checker(args.url, args.user, args.password, Path(args.screenshots_dir) if args.screenshots_dir else None)
    base = c.url
    is_secure_context = base.startswith("https://") or "localhost" in base or "127.0.0.1" in base
    parsed_url = urlparse(base)
    expected_port = parsed_url.port or (443 if parsed_url.scheme == "https" else 80)

    with sync_playwright() as p:
        browser = p.chromium.launch()
        context = browser.new_context(
            viewport={"width": 1440, "height": 900},
            locale="de-DE",
            device_scale_factor=1,
            ignore_https_errors=True,
        )
        page = context.new_page()
        page.on("pageerror", lambda err: c.page_errors.append(str(err)))
        page.on("console", lambda msg: (c.console_errors.append(msg.text) if msg.type == "error" else None))
        page.on("requestfailed", lambda req: c.failed_requests.append(f"{req.method} {req.url} ({req.failure})"))

        # ── Login-Seite ───────────────────────────────────────────────────
        page.goto(base + "/", wait_until="networkidle")
        c.expect("Login-Formular sichtbar", page.locator('[data-testid="login-form"]').is_visible())
        c.expect("Titel gesetzt", page.title() == "HA Backup Server", page.title())

        for w in (320, 390):
            page.set_viewport_size({"width": w, "height": 844})
            page.wait_for_timeout(120)
            check_overflow(page, w, "Login", c)
            ctrl = page.evaluate(CONTROLS_JS)
            c.expect(f"Login {w}px: Inputs ≥ 16px", not ctrl["inputsBad"], json.dumps(ctrl["inputsBad"]))
            c.expect(f"Login {w}px: Touch-Ziele ≥ 40px", not ctrl["buttonsSmall"], json.dumps(ctrl["buttonsSmall"]))

        page.set_viewport_size({"width": 1440, "height": 900})
        # Falsches Passwort → Fehlermeldung
        c.console_errors.clear()
        page.fill("#login-user", c.user)
        page.fill("#login-password", "definitiv-falsch")
        page.click('[data-testid="login-submit"]')
        page.wait_for_selector('[data-testid="login-error"]', timeout=8000)
        err_text = page.inner_text('[data-testid="login-error"]')
        c.expect("Falsches Passwort zeigt Fehler", "falsch" in err_text.lower(), err_text)

        # ── Anmelden ──────────────────────────────────────────────────────
        page.fill("#login-password", c.password)
        page.click('[data-testid="login-submit"]')
        page.wait_for_selector('[data-testid="status-card"]', timeout=12000)
        page.wait_for_selector('[data-testid="cred-dashboard-user"]', timeout=12000)
        page.wait_for_timeout(350)
        c.expect("Dashboard nach Login sichtbar", page.locator('[data-testid="status-card"]').is_visible())
        badge = page.inner_text('[data-testid="health-badge"]').strip()
        c.ok(f"Health-Badge: {badge}")
        age_text = page.inner_text('[data-testid="status-age"]').strip()
        c.expect("Alter des letzten Backups angezeigt", "vor" in age_text or "gerade" in age_text, age_text)
        share_text = page.locator('[data-testid="share-card"]').inner_text()
        c.expect("Share-Karte: Samba läuft", "Samba läuft" in share_text, share_text[:100])
        if args.expect_ip:
            c.expect("Share-Karte zeigt Server-IP", args.expect_ip in share_text, share_text[:160])
        c.expect("Einrichtungshilfe sichtbar", page.locator('[data-testid="setup-guide"]').is_visible())
        c.expect("Einrichtungshilfe nennt CIFS", "Samba/Windows (CIFS)" in page.locator('[data-testid="setup-guide"]').inner_text())
        backup_items = page.locator('[data-testid="backup-list"] .backup-item').count()
        c.expect("Backup-Liste enthält Einträge", backup_items >= 1, f"{backup_items} Einträge")
        c.expect("Keine JS-Page-Errors", not c.page_errors, "; ".join(c.page_errors[:3]))

        # ── Zugangsdaten-Karte ────────────────────────────────────────────
        cred_card = page.locator('[data-testid="credentials-card"]')
        c.expect("Zugangsdaten-Karte sichtbar", cred_card.is_visible())
        c.expect("Zugangsdaten: Dashboard-Benutzer", page.inner_text('[data-testid="cred-dashboard-user"]').strip() == c.user, page.inner_text('[data-testid="cred-dashboard-user"]'))
        c.expect("Zugangsdaten: Dashboard-URL", page.inner_text('[data-testid="cred-dashboard-url"]').strip().startswith("http"), page.inner_text('[data-testid="cred-dashboard-url"]'))
        c.expect("Zugangsdaten: SMB-Benutzer sichtbar", bool(page.inner_text('[data-testid="cred-smb-user"]').strip()), page.inner_text('[data-testid="cred-smb-user"]'))
        c.expect("Zugangsdaten: SMB-Freigabe sichtbar", bool(page.inner_text('[data-testid="cred-smb-share"]').strip()), page.inner_text('[data-testid="cred-smb-share"]'))
        dash_mask = page.inner_text('[data-testid="dashboard-password"]')
        smb_mask = page.inner_text('[data-testid="smb-password"]')
        c.expect("Passwörter initial maskiert", "•" in dash_mask and "•" in smb_mask, f"{dash_mask!r} / {smb_mask!r}")
        page.click('[data-testid="toggle-dashboard-password"]')
        dash_plain = page.inner_text('[data-testid="dashboard-password"]')
        c.expect("Dashboard-Passwort einblendbar", dash_plain == c.password, dash_plain)
        page.click('[data-testid="toggle-smb-password"]')
        smb_plain = page.inner_text('[data-testid="smb-password"]')
        c.expect("SMB-Passwort einblendbar", "•" not in smb_plain and len(smb_plain.strip()) >= 4, smb_plain)
        page.click('[data-testid="toggle-dashboard-password"]')
        page.click('[data-testid="toggle-smb-password"]')
        c.expect("SMB-Passwort wieder maskiert", "•" in page.inner_text('[data-testid="smb-password"]'))
        guide_text = page.locator('[data-testid="setup-guide"]').inner_text()
        c.expect("Einrichtungshilfe ohne Klartext-Passwort", smb_plain.strip() not in guide_text, "Passwort steht im Guide")
        c.expect("Einrichtungshilfe bietet Passwort-Kopieren", page.locator('[data-testid="setup-guide"] button[aria-label="SMB-Passwort kopieren"]').count() >= 1)
        expected_share = page.inner_text('[data-testid="cred-smb-share"]').strip()
        expected_smb_user = page.inner_text('[data-testid="cred-smb-user"]').strip()

        # ── Überläufe / Darstellung Dashboard ─────────────────────────────
        all_widths = MOBILE_WIDTHS + TABLET_WIDTHS + DESKTOP_WIDTHS
        for w in all_widths:
            check_overflow(page, w, "Dashboard", c)
        for w in (320, 390):
            check_controls(page, w, "Dashboard", c)

        # ── Einstellungen ─────────────────────────────────────────────────
        page.set_viewport_size({"width": 1440, "height": 900})
        page.click('[data-testid="nav-settings"]')
        page.wait_for_selector('[data-testid="settings-view"]', timeout=8000)
        page.wait_for_timeout(200)
        for card in ("settings-samba", "settings-dashboard", "settings-limits", "settings-port", "settings-info"):
            c.expect(f"Einstellungen: {card} sichtbar", page.locator(f'[data-testid="{card}"]').is_visible())
        actual_share = page.input_value('[data-testid="set-share"]').strip()
        c.expect("Einstellungen: Share vorbefüllt", actual_share == expected_share, f"{actual_share} != {expected_share}")
        actual_smb_user = page.input_value('[data-testid="set-smb-user"]').strip()
        c.expect("Einstellungen: SMB-Benutzer vorbefüllt", actual_smb_user == expected_smb_user, actual_smb_user)
        c.expect("Einstellungen: Allowlist enthält Loopback", "127.0.0.1" in page.input_value('[data-testid="set-allow"]'))
        c.expect("Einstellungen: Auth-Benutzer vorbefüllt", page.input_value('[data-testid="set-auth-user"]').strip() == c.user)
        actual_port = page.input_value('[data-testid="set-port"]').strip()
        c.expect("Einstellungen: Port vorbefüllt", actual_port.isdigit() and 1024 <= int(actual_port) <= 65535, actual_port)
        for w in all_widths:
            check_overflow(page, w, "Einstellungen", c)
        for w in (320, 390):
            check_controls(page, w, "Einstellungen", c)

        # Client-Validierung (keine Änderung): ungültige Allowlist
        page.set_viewport_size({"width": 1280, "height": 900})
        page.fill('[data-testid="set-allow"]', "ungültig")
        page.click('[data-testid="save-samba"]')
        page.wait_for_selector('[data-testid="samba-feedback"]', timeout=5000)
        rss_text = page.inner_text('[data-testid="samba-feedback"]')
        c.expect("Samba-Validierung: ungültige IP/CIDR", "IP/CIDR" in rss_text, rss_text)
        page.fill('[data-testid="set-allow"]', "127.0.0.1 192.168.178.0/24")

        # Client-Validierung (keine Änderung): zu kleiner Port
        orig_port = page.input_value('[data-testid="set-port"]')
        page.fill('[data-testid="set-port"]', "80")
        page.click('[data-testid="save-port"]')
        page.wait_for_selector('[data-testid="port-feedback"]', timeout=5000)
        port_text = page.inner_text('[data-testid="port-feedback"]')
        c.expect("Port-Validierung: 1024–65535", "1024" in port_text, port_text)
        page.fill('[data-testid="set-port"]', orig_port)

        # Limits speichern (idempotent: gleiche Werte) → Helferdienst-Kette
        warn_val = page.input_value('[data-testid="set-warn-hours"]')
        error_val = page.input_value('[data-testid="set-error-hours"]')
        page.click('[data-testid="save-limits"]')
        page.wait_for_selector('[data-testid="limits-feedback"]', timeout=12000)
        limits_text = page.inner_text('[data-testid="limits-feedback"]')
        c.expect("Limits speichern über UI + Helferdienst", "gespeichert" in limits_text.lower(), limits_text)
        c.expect("Limits unverändert", page.input_value('[data-testid="set-warn-hours"]') == warn_val and page.input_value('[data-testid="set-error-hours"]') == error_val)

        # Fokus-Sichtbarkeit (Desktop, Übersicht)
        page.click('[data-testid="nav-overview"]')
        page.wait_for_selector('[data-testid="status-card"]', timeout=8000)
        page.set_viewport_size({"width": 1280, "height": 900})
        page.wait_for_timeout(160)
        page.keyboard.press("Tab")
        focus_info = page.evaluate(
            """() => { const a = document.activeElement; const s = getComputedStyle(a); return {tag: a.tagName, visible: a.matches(':focus-visible'), outlineWidth: s.outlineWidth, outlineStyle: s.outlineStyle}; }"""
        )
        c.expect(
            "Tastatur-Fokus sichtbar (:focus-visible)",
            bool(focus_info["visible"]) and focus_info["outlineStyle"] != "none" and focus_info["outlineWidth"] != "0px",
            json.dumps(focus_info),
        )

        # ── Screenshots ───────────────────────────────────────────────────
        if c.screenshots_dir:
            c.screenshots_dir.mkdir(parents=True, exist_ok=True)
            page.set_viewport_size({"width": 1440, "height": 900})
            page.wait_for_timeout(300)
            page.screenshot(path=str(c.screenshots_dir / "preview.png"))
            page.set_viewport_size({"width": 390, "height": 844})
            page.wait_for_timeout(300)
            page.screenshot(path=str(c.screenshots_dir / "preview-mobile.png"))
            page.set_viewport_size({"width": 1440, "height": 900})
            page.click('[data-testid="nav-settings"]')
            page.wait_for_selector('[data-testid="settings-view"]', timeout=8000)
            page.wait_for_timeout(300)
            page.screenshot(path=str(c.screenshots_dir / "preview-settings.png"), full_page=True)
            page.click('[data-testid="nav-overview"]')
            page.wait_for_selector('[data-testid="status-card"]', timeout=8000)
            c.ok(f"Screenshots gespeichert: {c.screenshots_dir}/preview.png, preview-mobile.png, preview-settings.png")

        # ── PWA-Bausteine ─────────────────────────────────────────────────
        pwa = page.evaluate(
            """async () => {
                const out = {};
                const meta = (sel) => document.querySelector(sel);
                out.viewport = meta('meta[name=viewport]')?.content || '';
                out.theme = meta('meta[name=theme-color]')?.content || '';
                out.apple = meta('link[rel=apple-touch-icon]')?.getAttribute('href') || '';
                out.manifestHref = meta('link[rel=manifest]')?.getAttribute('href') || '';
                const rm = await fetch('/manifest.webmanifest');
                out.manifestStatus = rm.status;
                out.manifestType = rm.headers.get('content-type') || '';
                const manifest = await rm.json();
                out.manifest = manifest;
                out.icons = [];
                for (const icon of manifest.icons || []) {
                    const r = await fetch(icon.src);
                    const img = new Image();
                    const loaded = new Promise((resolve) => { img.onload = () => resolve(true); img.onerror = () => resolve(false); img.src = icon.src; });
                    const ok = await loaded;
                    out.icons.push({src: icon.src, sizes: icon.sizes, purpose: icon.purpose, status: r.status, naturalWidth: img.naturalWidth, naturalHeight: img.naturalHeight, loaded: ok});
                }
                const rs = await fetch('/sw.js');
                out.swStatus = rs.status;
                out.swType = rs.headers.get('content-type') || '';
                return out;
            }"""
        )
        manifest = pwa["manifest"]
        c.expect("Manifest-Link vorhanden", pwa["manifestHref"] == "/manifest.webmanifest", pwa["manifestHref"])
        c.expect("Manifest 200", pwa["manifestStatus"] == 200, str(pwa["manifestStatus"]))
        c.expect(
            "Manifest-Felder",
            manifest.get("name") and manifest.get("short_name") and manifest.get("start_url") == "/" and manifest.get("display") == "standalone" and manifest.get("theme_color") and manifest.get("background_color"),
            json.dumps(manifest)[:200],
        )
        sizes = {i["sizes"] for i in manifest.get("icons", [])}
        c.expect("Manifest-Icons 192 + 512 + maskable", {"192x192", "512x512"}.issubset(sizes) and any(i.get("purpose") == "maskable" for i in manifest.get("icons", [])), str(sizes))
        icons_ok = all(i["status"] == 200 and i["naturalWidth"] == int(i["sizes"].split("x")[0]) for i in pwa["icons"])
        c.expect("Alle Icons 200 + korrekte naturalWidth", icons_ok, json.dumps(pwa["icons"]))
        c.expect("viewport-fit=cover gesetzt", "viewport-fit=cover" in pwa["viewport"], pwa["viewport"])
        c.expect("theme-color gesetzt", "#0f766e" in pwa["theme"].lower(), pwa["theme"])
        c.expect("apple-touch-icon 180", "apple-touch-icon-180.png" in pwa["apple"], pwa["apple"])
        c.expect("sw.js 200", pwa["swStatus"] == 200, str(pwa["swStatus"]))

        # ── Service Worker + Offline ──────────────────────────────────────
        if is_secure_context:
            sw_state = page.evaluate(
                """async () => {
                    const reg = await navigator.serviceWorker.ready;
                    return {scope: reg.scope, active: !!reg.active, script: reg.active?.scriptURL || ''};
                }"""
            )
            c.expect("Service Worker aktiv (localhost)", sw_state["active"] and sw_state["script"].endswith("/sw.js"), json.dumps(sw_state))
            page.wait_for_timeout(400)
            caches_keys = page.evaluate("async () => await caches.keys()")
            c.expect("SW-Cache angelegt", any(k.startswith("habackup-shell-") for k in caches_keys), str(caches_keys))
            # Offline: App-Shell + letzter Stand (sessionStorage) statt weißer Seite
            page.reload(wait_until="networkidle")
            page.wait_for_selector('[data-testid="status-card"]', timeout=8000)
            context.set_offline(True)
            c.offline_expected = True
            c.failed_requests.clear()
            c.console_errors.clear()
            page.reload(wait_until="domcontentloaded")
            try:
                page.wait_for_selector('[data-testid="offline-banner"]', timeout=8000)
                banner_visible = True
            except Exception:
                banner_visible = False
            c.expect("Offline: App-Shell lädt (kein weißer Bildschirm)", page.locator("#root").inner_text().strip() != "", page.locator("#root").inner_text()[:80])
            c.expect("Offline: klare Offline-Meldung", banner_visible, "offline-banner fehlt")
            c.expect("Offline: letzter Stand sichtbar", page.locator('[data-testid="status-card"]').is_visible())
            context.set_offline(False)
            page.wait_for_timeout(300)
        else:
            c.ok("Service Worker/Offline übersprungen (kein Secure Context – LAN-HTTP; im README dokumentiert)")

        # ── Konsole / Netzwerk ────────────────────────────────────────────
        serious_console = [m for m in c.console_errors if "401" not in m]
        if is_secure_context:
            serious_console = [m for m in serious_console if "ERR_INTERNET_DISCONNECTED" not in m and "Failed to load resource" not in m]
        c.expect("Keine JS-Konsolenfehler", not serious_console, "; ".join(serious_console[:5]))
        c.expect("Keine Page-Errors am Ende", not c.page_errors, "; ".join(c.page_errors[:3]))

        browser.close()

    print("\n==============================================")
    print(f"UI-Checks: {c.passes} bestanden, {len(c.failures)} Fehler")
    print("==============================================")
    if c.failures:
        for f in c.failures:
            print(" - " + f)
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Playwright UI-Check für HA Backup Server")
    parser.add_argument("--url", required=True)
    parser.add_argument("--user", default="admin")
    parser.add_argument("--password", required=True)
    parser.add_argument("--screenshots-dir", default="")
    parser.add_argument("--expect-ip", default="")
    args = parser.parse_args()
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
