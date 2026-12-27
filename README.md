# HA Backup Server – Proxmox-LXC als Backup-Ziel für Home Assistant

> **English:** A one-command Proxmox VE LXC installer that turns an always-on Proxmox server into a Home Assistant backup target: Samba share with a separate data volume (or a bind-mounted USB disk), a read-only status dashboard with PWA, and clear Home Assistant setup steps. Home Assistant connects natively via *Settings → System → Storage* (Samba/Windows CIFS, usage *Backup*). German UI.

![Vorschaubild des Dashboards](docs/preview.png)

Ein kleiner, unprivilegierter LXC mit **Samba-Freigabe für Home-Assistant-Backups** und einem **Status-Dashboard** (Speicherbelegung, Backup-Liste, Alter des letzten Backups, Einrichtungshilfe). Home Assistant legt seine verschlüsselten `.tar`-Backups direkt auf der Freigabe ab – Zeitplan, Aufbewahrung und Verschlüsselung bleiben wie gewohnt in Home Assistant.

| Übersicht (Desktop) | Mobil |
| --- | --- |
| ![Dashboard Desktop](docs/preview.png) | ![Dashboard Mobil](docs/preview-mobile.png) |

> Screenshots: lokale Testdaten (werden nach dem Live-Test durch Aufnahmen der echten Instanz ersetzt).

---

## Schnellstart (Proxmox VE)

Auf dem **Proxmox-Host als root** (Proxmox-Shell / SSH):

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh)"
```

Der Installer fragt nach Container-ID, optional statischer IP, Datenvolumen (Default **32 GB**), optional einem Host-Pfad für eine USB-Platte, optional der erlaubten HA-IP und dem Root-Passwort. **Enter** übernimmt die Defaults.

Ohne Rückfragen (Automation):

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh)" -- --non-interactive
```

Mit eigener Datengröße, USB-Platte und HA-IP:

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh)" \
  -- --data-size 64 --data-path /mnt/usb/ha-backup --ha-ip 192.168.1.20
```

Am Ende zeigt der Installer **Dashboard-URL**, **SMB-Freigabe + Zugangsdaten** und **Dashboard-Login**. Dieselben Zugangsdaten liegen im Container unter `/root/ha-backup-credentials.txt` (0600).

---

## Was der Installer macht

1. Prüft root-Rechte, `pct` und die Proxmox-Umgebung.
2. Lädt das **Debian-13-LXC-Template** (Fallback Debian 12, passend zur Host-Architektur).
3. Prüft den **Platz für Rootfs und Datenvolumen** getrennt:
   - Thin-Pools (`lvmthin`/`zfspool`/`btrfs`) nur, wenn nach der Disk mindestens **25 % (min. 5 GB)** frei bleiben.
   - `dir`/`lvm` nur mit mindestens **2 GB Reserve**.
   - Reicht der Platz nicht, bricht der Installer **vor** `pct create` ab und nennt die Optionen (`--data-size`, `--data-path`, `--storage`/`--data-storage`).
4. Legt einen **unprivilegierten LXC** an: `--hostname habackup`, 1 vCPU, 512 MB RAM, 4 GB Rootfs, `onboot: 1` (explizit gesetzt und geprüft), DHCP oder statische IP.
5. Hängt das Datenverzeichnis **separat** ein:
   - Standard: eigenes Proxmox-Datenvolumen (`--data-size`, Default 32 GB) auf `/srv/ha-backup`.
   - Alternativ: `--data-path /mnt/usb/ha-backup` als Bind-Mount einer USB-Platte bzw. eines NAS-Mounts (Besitzrechte für den unprivilegierten Container werden gesetzt).
6. Installiert im Container **Samba** (`smbd`, kein NetBIOS), **Python-venv** (FastAPI + uvicorn) und das **vorgebaute React/Vite-Frontend**; kein Node/Build im Container.
7. Richtet Samba ein: nur SMB2/3 auf Port 445, **kein Gastzugang**, ein dedizierter Benutzer, `hosts allow` nur für die HA-IP/das Subnetz (`--ha-ip`, Default: `/24` des Containers).
8. Macht einen **SMB-Selbsttest** (schreiben, lesen, löschen einer Testdatei über `smbclient`).
9. Startet `smbd` und das Dashboard als gehärtete systemd-Services und prüft Healthcheck, UI/PWA-Assets, API-Sperre ohne Anmeldung (401) und API mit Anmeldung (200).

---

## In Home Assistant einbinden

1. In Home Assistant **Einstellungen → System → Speicher → Speicher hinzufügen** öffnen.
2. Eintragen:
   | Feld | Wert |
   | --- | --- |
   | Typ | **Samba/Windows (CIFS)** |
   | Nutzung | **Backup** |
   | Server | Container-IP (aus der Installer-Zusammenfassung) |
   | CIFS-Freigabe | `habackup` (bzw. `--share`) |
   | Benutzername | `habackup` (bzw. `--smb-user`) |
   | Passwort | SMB-Passwort aus der Installer-Zusammenfassung |
   | Protokoll | Auto (2.1+) |
3. Unter **Einstellungen → System → Backups → Backup-Einstellungen → Orte** die neue Freigabe als Backup-Ziel aktivieren.
4. Automatisches Backup einrichten (z. B. täglich, 3 Backups behalten) und das **Emergency Kit** mit dem Schlüssel sicher aufbewahren.
5. Ein manuelles Backup starten → es erscheint wenig später in der Backup-Liste des Dashboards. **Einmal einen Restore testen.**

> Backups werden von Home Assistant verschlüsselt abgelegt. Ohne Emergency-Kit bzw. Passwort sind sie nicht wiederherstellbar – das Passwort gehört nicht auf denselben Server.

---

## Dashboard

`http://<CT-IP>:8080/` – nur lesend, HTTP Basic Auth (Benutzer `admin`, Passwort aus der Zusammenfassung; Passwort-Hash liegt in `/opt/habackup/.env.runtime`):

- **Backup-Status:** Ampel + Alter des letzten Backups (grün bis 36 h, gelb bis 7 Tage, rot danach, grau wenn noch kein Backup da ist).
- **Speicher:** Belegung, frei/belegt, Anzahl und Gesamtgröße der Backups.
- **Samba-Freigabe:** Status, Server-IP, Freigabename, Netzwerkpfad (`\\IP\habackup`), Benutzer – mit Kopierknöpfen.
- **Backup-Liste:** Datei, Größe, Datum, Alter (neueste zuerst).
- **Einrichtungshilfe:** die Schritte für Home Assistant mit den konkreten Werten.

Es gibt bewusst **keine** Schreib-, Lösch- oder Download-Aktionen im Dashboard. Backups werden ausschließlich per SMB von Home Assistant gelesen/geschrieben; Löschung und Aufbewahrung steuert Home Assistant.

**PWA/Offline:** Manifest, Icons (192/512/maskable, apple-touch-icon) und Service Worker sind vorhanden. Über `http://<CT-IP>:8080` (kein Secure Context) legen Browser keinen Service Worker an – Manifest und „Zum Home-Bildschirm“ funktionieren, vollständige PWA-Installierbarkeit und Offline-Cache brauchen HTTPS (Reverse Proxy) oder einen `localhost`-Tunnel. Das Dashboard cached nur die App-Shell; `/api/*` und `/health` werden nie gecacht. Offline zeigt es den letzten Stand aus der Session (sessionStorage) mit klarem Offline-Hinweis.

---

## Optionen

| Option | Env | Default | Bedeutung |
| --- | --- | --- | --- |
| `--id <CTID>` | `CTID` | nächste freie ID | Container-ID |
| `--data-size <GB>` | `DATA_SIZE` | `32` | Größe des Backup-Datenvolumens |
| `--data-storage <Name>` | `DATA_STORAGE` | automatisch | Storage für das Datenvolumen (sonst Auto-Wahl mit Reserve) |
| `--data-path <Pfad>` | `DATA_PATH` | – | Host-Verzeichnis per Bind-Mount nutzen (z. B. `/mnt/usb/ha-backup`); kein PVE-Datenvolumen |
| `--ha-ip <IP/CIDR>` | `HA_IP` | `/24` des Containers | nur diese IP/CIDR darf auf Samba zugreifen (Loopback bleibt erlaubt) |
| `--share <Name>` | `SHARE_NAME` | `habackup` | SMB-Freigabename |
| `--smb-user <Name>` | `SMB_USER` | `habackup` | SMB-Benutzer |
| `--smb-password <PW>` | `SMB_PASSWORD` | generiert | SMB-Passwort (4–128 Zeichen; `a–z A–Z 0–9 . _ @ + = : , / -`) |
| `--port <Port>` | `PORT` | `8080` | Dashboard-Port |
| `--auth-user <Name>` | `AUTH_USER` | `admin` | Dashboard-Benutzer |
| `--auth-password <PW>` | `AUTH_PASSWORD` | generiert | Dashboard-Passwort (gleiche Zeichenregeln) |
| `--cores <N>` | `CPU` | `1` | vCPU-Kerne |
| `--memory <MB>` | `RAM` | `512` | RAM |
| `--disk <GB>` | `DISK` | `4` | Rootfs-Größe |
| `--storage <Name>` | `STORAGE` | automatisch | Storage für rootfs |
| `--template-storage <Name>` | `TEMPLATE_STORAGE` | automatisch | Storage für das LXC-Template |
| `--bridge <Name>` | `BRIDGE` | `vmbr0` | Netzwerk-Bridge |
| `--ip <CIDR>` | `STATIC_IP` | DHCP | statische IP, z. B. `192.168.1.50/24` |
| `--gateway <IP>` | `GATEWAY` | – | Gateway zur statischen IP |
| `--password <PW>` | `CT_PASSWORD` | generiert | Root-Passwort des Containers |
| `--update` | – | – | Code/Deps aktualisieren; Konfiguration, Passwörter und Daten bleiben erhalten |
| `--status` | – | – | Zustand, Dienste, Belegung, Backups/Alter anzeigen |
| `--uninstall [--yes]` | – | – | Container entfernen (`--data-path`-Host-Daten bleiben erhalten) |
| `--force` | – | – | vorhandenen `habackup`-Container an derselben ID neu aufsetzen |
| `--yes`, `--non-interactive`, `--debug`, `--print-inner`, `--help` | – | – | Komfort/Diagnose/Tests |

Beispiele:

```bash
# Bestehenden Container aktualisieren (CTID wird per Hostname gefunden, wenn --id fehlt)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh)" -- --update

# Zustand anzeigen
... -- --status

# Entfernen (Container inkl. PVE-Datenvolumen; Bind-Mount-Daten auf dem Host bleiben)
... -- --uninstall --yes

# Passwort ändern
... -- --update --smb-password 'NeuesSMBPasswort'
... -- --update --auth-password 'NeuesDashboardPasswort'
```

---

## Speicherplanung & Datensicherheit

- Home Assistant legt Backups verschlüsselt als `.tar` auf der Freigabe ab. Wie groß ein Backup ist, hängt von Add-ons/Medien ab (typisch einige hundert MB bis wenige GB). Mit der empfohlenen Aufbewahrung (z. B. 3 Backups) sollte das Datenvolumen mindestens das 3–5-fache einer Backup-Größe fassen; Default **32 GB**, bei Medien/Add-ons mehr wählen (`--data-size 64` oder größer).
- **Für echten Ausfallschutz** sollte das Backup nicht auf derselben physischen Platte liegen wie Home Assistant: `--data-path /mnt/usb/ha-backup` auf einer USB-SSD/HDD liefert echten separaten Speicher und belastet den Proxmox-Storage nicht. Dieses Projekt ersetzt außerdem **kein** Proxmox-VM-Backup/PBS (für die HAOS-VM weiterhin vzdump/PBS nutzen) und ersetzt keine 3-2-1-Strategie (zweite Kopie, eine außer Haus).
- **Bind-Mount (`--data-path`):** Das Verzeichnis muss existieren bzw. dessen Elternverzeichnis (USB-Platte vorher mounten). Der Installer setzt die Besitzrechte für den unprivilegierten Container (UID-Mapping über `/etc/subuid`, üblich `100000`). Bei NFS-Mounts mit root-squash kann `chown` scheitern – dann Schreibrechte prüfen. Bei `--uninstall` werden Host-Daten **nie** gelöscht.
- **Samba-Sicherheit:** Nur SMB2/3 (Port 445, kein NetBIOS), kein Gastzugang, `hosts allow` auf HA-IP/Subnetz beschränkt, ein dedizierter Systembenutzer. Für maximale Abschottung `--ha-ip 192.168.1.20` (einzelne HA-IP) setzen. Keine Portfreigabe ins Internet.
- **Dashboard:** HTTP Basic Auth; Passwort nur als PBKDF2-SHA256-Hash gespeichert; `/health` ist öffentlich (Status/Version). API ausschließlich lesend.
- Zugangsdaten stehen in der Installer-Zusammenfassung und unter `/root/ha-backup-credentials.txt` (0600) im Container. Nach dem Notieren im Passwortmanager kann die Datei gelöscht werden (`pct exec <CTID> -- rm /root/ha-backup-credentials.txt`); Samba-Passwort und Dashboard-Passwort bleiben funktionsfähig.

---

## Update, Status, Uninstall

- **Update** über denselben veröffentlichten One-Liner mit `--update`. Es werden Code, Python-Abhängigkeiten und Unit aktualisiert; Daten in `/srv/ha-backup`, Samba-Konfiguration und Passwörter bleiben erhalten (Konfig-/Credential-Hashes werden vorher/nachher verglichen). Ein gestoppter Container wird gestartet. Passwörter lassen sich mit `--smb-password` / `--auth-password` gezielt neu setzen; `--port`, `--share`, `--smb-user` (nur mit neuem Passwort), `--auth-user` und `--ha-ip` werden übernommen.
- **Status** zeigt Containerzustand, `habackup-web`/`smbd`, IP, Dashboard-URL, Health-Code, Freigabe, Backup-Anzahl/-Größe/neuestes Backup. Exit-Code 1, wenn Container aus oder ein Dienst inaktiv ist.
- **Uninstall** stoppt und entfernt den Container (`pct destroy --purge`). Bei einem Bind-Mount (`--data-path`) bleibt das Host-Verzeichnis erhalten und wird mit Hinweis gemeldet.

Typische Fehlerbilder:

| Symptom | Ursache / Lösung |
| --- | --- |
| Home Assistant meldet CIFS-Verbindung fehlgeschlagen | Server-IP/Freigabe/Benutzer/Passwort prüfen; `hosts allow` auf HA-IP setzen (`--update --ha-ip …`); SMB-Protokoll in HA auf „Auto (2.1+)“; `--status` prüfen (`smbd=active`) |
| `Kein Storage hat genug Platz für …` | Aufräumen, `--data-size` kleiner, `--data-path /mnt/usb/ha-backup` (USB-Platte) oder `--storage`/`--data-storage` explizit setzen |
| `Daten-Mount /srv/ha-backup fehlt` | `pct config <CTID>` / `mp0` prüfen; bei Bind-Mount Platte gemountet? |
| SMB-Selbsttest fehlgeschlagen | `pct exec <CTID> -- journalctl -u smbd -n 80`; Samba-Konfig mit `testparm -s` prüfen |
| Dashboard-Passwort vergessen | `--update --auth-password 'Neu…'` |
| Update meldet „SMB-Benutzer ändern: bitte zusätzlich --smb-password angeben“ | Benutzerwechsel immer mit neuem Passwort: `--update --smb-user neu --smb-password '…'` |

---

## Tests & Verifikation

- **Backend (pytest):** 23 Tests – Auth/Hash, Statuslogik (Backup-Liste, Altersampel, Disk-Usage), API (401/200, Security-Header, Cache, Doku deaktiviert), Env-Konfiguration.
  ```bash
  cd app/backend && PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 python3 -m pytest -q
  ```
- **Mock-PVE-Harness:** 244 Checks – Help, `--print-inner` (Syntax/Substitution), Options-Validierung, Storage-Wahl (Thin/Fallback/Bytes/voll/Daten zu groß/explizit), Template-Arch, VM-ID-Kollision, Install (Volume + `--data-path`), Passwort-Generierung, Allowlist, One-Liner-Formen, Idempotenz/`--force`, Update (Erhalt, gestoppt, neue Passwörter, Port, Share, Benutzer, HA-IP), Status (läuft/gestoppt/fehlt), Uninstall (Bind-Daten bleiben), Fehlerkette/Verify-Fehler.
  ```bash
  bash harness/run.sh
  ```
- **UI-Check (Playwright):** 48 Checks – Login, falsches Passwort, Dashboard-Inhalte, Überläufe Mobile 320–430 px + Tablet 768 px + Desktop 1024–1920 px, Touch-Ziele ≥ 40 px, Inputs ≥ 16 px, `:focus-visible`, PWA-Manifest/Icons, Service Worker, Offline-Shell + Offline-Meldung, keine JS-Fehler; Screenshots.
  ```bash
  python3 harness/ui_check.py --url http://127.0.0.1:8080 --user admin --password '…' --screenshots-dir docs
  ```
- `bash -n` und `shellcheck -S warning` für Installer und gerendertes Inner-Script sind grün.

### Live-Nachweis

_Folgt nach dem Live-Test auf ProxSmartHome (Datum, Commit, CT-ID/IP, Exit-Codes, Update-/Reboot-Test, UI-Check, Screenshots)._

---

## Was das Projekt bewusst nicht ist

- Kein Ersatz für Proxmox-Backups der HAOS-VM (vzdump/PBS) und keine 3-2-1-Automatik.
- Kein Web-Frontend zum Bearbeiten/Löschen von Backups – dafür ist Home Assistant zuständig.
- Kein NFS-Server (Samba/CIFS ist der zuverlässige Weg im unprivilegierten LXC; Home Assistant unterstützt CIFS nativ).

## Lizenz

MIT – siehe [LICENSE](LICENSE).
