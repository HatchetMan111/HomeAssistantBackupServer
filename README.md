# HA Backup Server – Proxmox-LXC als Backup-Ziel für Home Assistant

> **English:** A one-command Proxmox VE LXC installer that turns an always-on Proxmox server into a Home Assistant backup target: Samba share with a separate data volume (or a bind-mounted USB disk), a dashboard with credentials card and a full web settings area (Samba share/login, Home Assistant allowlist, dashboard login, alert thresholds, dashboard port) backed by a small root helper service over a Unix socket, PWA support, and clear Home Assistant setup steps. Home Assistant connects natively via *Settings → System → Storage* (Samba/Windows CIFS, usage *Backup*). German UI.

![Vorschaubild des Dashboards](docs/preview.png)

Ein kleiner, unprivilegierter LXC mit **Samba-Freigabe für Home-Assistant-Backups**, einem **Dashboard** (Status, Zugangsdaten, Backup-Liste, Einrichtungshilfe) und einem **Einstellungsbereich im Browser**: Samba-Freigabe, SMB-Login, HA-Allowlist, Dashboard-Zugang, Ampel-Schwellen und Port lassen sich direkt in der UI ändern – ohne SSH. Home Assistant legt seine verschlüsselten `.tar`-Backups direkt auf der Freigabe ab – Zeitplan, Aufbewahrung und Verschlüsselung bleiben wie gewohnt in Home Assistant.

| Übersicht (Desktop) | Mobil |
| --- | --- |
| ![Dashboard Desktop](docs/preview.png) | ![Dashboard Mobil](docs/preview-mobile.png) |

**Einstellungen im Dashboard:** ![Einstellungen](docs/preview-settings.png)

> Screenshots der frisch installierten Live-Instanz (CT 100 auf ProxSmartHome, 29.12.2026). Die drei Demo-Backup-Dateien wurden für die Aufnahme in die Freigabe gelegt und danach wieder entfernt.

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

**Als letzter Block gibt der Installer `JETZT ANMELDEN – ZUGANGSDATEN` aus** (auch bei `--update`), damit man sich sofort anmelden kann: Dashboard-URL, **Dashboard-Benutzer + Passwort**, SMB-Server, Freigabe, Pfad, **SMB-Benutzer + Passwort** – bei Neuinstallation zusätzlich Root-Benutzer + Root-Passwort. Dieselben Daten liegen im Container unter `/root/ha-backup-credentials.txt` (0600) und sind nach dem Anmelden in der **Zugangsdaten-Karte** des Dashboards sichtbar (mit Anzeigen/Kopieren). Alles Weitere stellst du dort unter **Einstellungen** ein.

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
7. Richtet Samba ein: nur SMB2/3 auf Port 445, **kein Gastzugang**, ein SMB-Login-Benutzer, `hosts allow` nur für die HA-IP/das Subnetz (`--ha-ip`, Default: `/24` des Containers). Der Dienstbenutzer `habackup` (Dateirechte, systemd, `force user` in Samba) bleibt fest; der SMB-Login-Benutzer kann davon abweichen und wird beim Ändern automatisch angelegt.
8. Macht einen **SMB-Selbsttest** (schreiben, lesen, löschen einer Testdatei über `smbclient`).
9. Installiert den **Root-Helferdienst `habackup-ctl`** (systemd, eigener Service, Unix-Socket `/run/habackup/ctl.sock`, Modus 0660, nur root und Dienstbenutzer `habackup`). Er wendet die Einstellungen aus dem Browser an (Samba-Konfiguration, `smbpasswd`, Zugangsdaten, Zugriffsschutz, Port), validiert alle Eingaben erneut und testet Samba nach jeder Änderung.
10. Startet `smbd`, das Dashboard und den Helferdienst als gehärtete systemd-Services und prüft Healthcheck, UI/PWA-Assets, API-Sperre ohne Anmeldung (401), API mit Anmeldung (200), Helfer-Socket und die Dienste.

---

## In Home Assistant einbinden

1. In Home Assistant **Einstellungen → System → Speicher → Speicher hinzufügen** öffnen.
2. Eintragen:
   | Feld | Wert |
   | --- | --- |
   | Typ | **Samba/Windows (CIFS)** |
   | Nutzung | **Backup** |
   | Server | Container-IP (aus Installer-Zusammenfassung bzw. Zugangsdaten-Karte) |
   | CIFS-Freigabe | `habackup` (bzw. `--share` / UI-Einstellung) |
   | Benutzername | `habackup` (bzw. `--smb-user` / UI-Einstellung) |
   | Passwort | SMB-Passwort aus der Installer-Zusammenfassung bzw. Zugangsdaten-Karte |
   | Protokoll | Auto (2.1+) |
3. Unter **Einstellungen → System → Backups → Backup-Einstellungen → Orte** die neue Freigabe als Backup-Ziel aktivieren.
4. Automatisches Backup einrichten (z. B. täglich, 3 Backups behalten) und das **Emergency Kit** mit dem Schlüssel sicher aufbewahren.
5. Ein manuelles Backup starten → es erscheint wenig später in der Backup-Liste des Dashboards. **Einmal einen Restore testen.**

> Backups werden von Home Assistant verschlüsselt abgelegt. Ohne Emergency-Kit bzw. Passwort sind sie nicht wiederherstellbar – das Passwort gehört nicht auf denselben Server. Wenn du Freigabe, SMB-Benutzer oder SMB-Passwort im Dashboard änderst, musst du den Netzwerkspeicher in Home Assistant entsprechend aktualisieren.

---

## Dashboard & Einstellungen

`http://<CT-IP>:8080/` – **HTTP Basic Auth** (Benutzer `admin`, Passwort aus der Zusammenfassung bzw. Zugangsdaten-Karte; der Passwort-Hash liegt in `/opt/habackup/.env.runtime`). Das Dashboard hat zwei Bereiche: **Übersicht** und **Einstellungen**.

**Übersicht**

- **Backup-Status:** Ampel + Alter des letzten Backups (Default: grün bis 36 h, gelb bis 7 Tage, rot danach, grau wenn noch kein Backup da ist).
- **Speicher:** Belegung, frei/belegt, Anzahl und Gesamtgröße der Backups.
- **Samba-Freigabe:** Status, Server-IP, Freigabename, Netzwerkpfad (`\\IP\habackup`), Benutzer – mit Kopierknöpfen.
- **Zugangsdaten-Karte:** Dashboard-Adresse, Dashboard-Benutzer/-Passwort, SMB-Server, Freigabe, SMB-Benutzer/-Passwort. Passwörter sind standardmäßig maskiert und lassen sich einzeln einblenden und kopieren; die Daten werden nur im angemeldeten Browser gehalten (nicht im Offline-Snapshot gespeichert).
- **Backup-Liste:** Datei, Größe, Datum, Alter (neueste zuerst).
- **Einrichtungshilfe:** die Schritte für Home Assistant mit den konkreten Werten inkl. Kopierknopf für das SMB-Passwort.

**Einstellungen** (alles direkt im Browser, ohne SSH)

- **Samba-Freigabe:** Share-Name, SMB-Benutzer, erlaubte HA-IPs/Subnetze (Allowlist; `127.0.0.1` wird automatisch ergänzt) und optional ein neues SMB-Passwort (mit Generator). Bei neuem SMB-Benutzer ist ein Passwort Pflicht. Der Helferdienst prüft die Konfiguration mit `testparm`, startet `smbd` neu, macht einen SMB-Selbsttest (schreiben/lesen/löschen) und rollt bei einem Fehler die alte Konfiguration und das alte Passwort zurück.
- **Dashboard-Zugang:** Dashboard-Benutzer und Passwort ändern (das aktuelle Passwort ist zur Bestätigung erforderlich; neues Passwort optional mit Wiederholung). Nach einer Änderung bleibst du angemeldet, weil das Dashboard den Login-Token aktualisiert.
- **Backup-Ampel:** Warn- und Fehlerschwelle in Stunden (1–8760, Fehlerschwelle ≥ Warnschwelle) mit Vorschau.
- **Dashboard-Port:** Port ändern (1024–65535). Das Dashboard startet neu und leitet automatisch auf die neue Adresse um; dort ist ggf. eine neue Anmeldung nötig. Der Port wird auch in `.env.runtime` und der Zugangsdaten-Datei aktualisiert.
- **Container & Version:** Version, Hostname, Server-IP, Datenverzeichnis. Container-ID, IP-Adresse, CPU/RAM, Storage und Root-Passwort werden auf dem Proxmox-Host beim Installieren verwaltet.

**Sicherheit & Grenzen**

- Schreibende Dashboard-Aufrufe benötigen Basic Auth, den CSRF-Header `X-HABACKUP-ACTION: 1` und eine same-origin `Origin` (falls gesetzt). Der Helferdienst prüft am Unix-Socket die Peer-UID (nur root oder `habackup`).
- Das Web-Dashboard läuft weiter unprivilegiert (`habackup`, `ProtectSystem=strict`, `NoNewPrivileges`). Passwörter werden nur über den Unix-Socket übertragen, nie als Kommandozeilenargument oder im Log. Der Root-Helferdienst `habackup-ctl` ist ein eigener systemd-Service mit festen Aktionen und vollständiger Eingabevalidierung.
- Backups werden ausschließlich per SMB von Home Assistant gelesen/geschrieben; das Dashboard liest/löscht/ändert keine Backup-Dateien. Zwei Aktionen ändern den Zugang: Samba-Freigabe/Login und Dashboard-Login; beide sind im UI sichtbar.
- Für HTTPS/Internetzugriff bitte einen Reverse Proxy mit TLS vor das Dashboard setzen; das Dashboard selbst terminiert kein TLS. Keine Portfreigabe ins Internet.

**PWA/Offline:** Manifest, Icons (192/512/maskable, apple-touch-icon) und Service Worker sind vorhanden. Über `http://<CT-IP>:8080` (kein Secure Context) legen Browser keinen Service Worker an – Manifest und „Zum Home-Bildschirm“ funktionieren, vollständige PWA-Installierbarkeit und Offline-Cache brauchen HTTPS (Reverse Proxy) oder einen `localhost`-Tunnel. Das Dashboard cached nur die App-Shell; `/api/*` und `/health` werden nie gecacht. Offline zeigt es den letzten Status-Stand aus der Session (sessionStorage) mit klarem Offline-Hinweis.

---

## Optionen

| Option | Env | Default | Bedeutung |
| --- | --- | --- | --- |
| `--id <CTID>` | `CTID` | nächste freie ID | Container-ID |
| `--data-size <GB>` | `DATA_SIZE` | `32` | Größe des Backup-Datenvolumens |
| `--data-storage <Name>` | `DATA_STORAGE` | automatisch | Storage für das Datenvolumen (sonst Auto-Wahl mit Reserve) |
| `--data-path <Pfad>` | `DATA_PATH` | – | Host-Verzeichnis per Bind-Mount nutzen (z. B. `/mnt/usb/ha-backup`); kein PVE-Datenvolumen |
| `--ha-ip <IP/CIDR>` | `HA_IP` | `/24` des Containers | nur diese IP/CIDR darf auf Samba zugreifen (Loopback bleibt erlaubt); später im Dashboard änderbar |
| `--share <Name>` | `SHARE_NAME` | `habackup` | SMB-Freigabename (später im Dashboard änderbar) |
| `--smb-user <Name>` | `SMB_USER` | `habackup` | SMB-Benutzer (später im Dashboard änderbar) |
| `--smb-password <PW>` | `SMB_PASSWORD` | generiert | SMB-Passwort (4–128 Zeichen; `a–z A–Z 0–9 . _ @ + = : , / -`; später im Dashboard änderbar) |
| `--port <Port>` | `PORT` | `8080` | Dashboard-Port (später im Dashboard änderbar) |
| `--auth-user <Name>` | `AUTH_USER` | `admin` | Dashboard-Benutzer (später im Dashboard änderbar) |
| `--auth-password <PW>` | `AUTH_PASSWORD` | generiert | Dashboard-Passwort (gleiche Zeichenregeln; später im Dashboard änderbar) |
| `--cores <N>` | `CPU` | `1` | vCPU-Kerne |
| `--memory <MB>` | `RAM` | `512` | RAM |
| `--disk <GB>` | `DISK` | `4` | Rootfs-Größe |
| `--storage <Name>` | `STORAGE` | automatisch | Storage für rootfs |
| `--template-storage <Name>` | `TEMPLATE_STORAGE` | automatisch | Storage für das LXC-Template |
| `--bridge <Name>` | `BRIDGE` | `vmbr0` | Netzwerk-Bridge |
| `--ip <CIDR>` | `STATIC_IP` | DHCP | statische IP, z. B. `192.168.1.50/24` |
| `--gateway <IP>` | `GATEWAY` | – | Gateway zur statischen IP |
| `--password <PW>` | `CT_PASSWORD` | generiert | Root-Passwort des Containers |
| `--update` | – | – | Code/Deps/Helfer aktualisieren; Konfiguration, Passwörter und Daten bleiben erhalten |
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

# Passwörter notfalls per Installer setzen (im Normalfall im Dashboard unter Einstellungen)
... -- --update --smb-password 'NeuesSMBPasswort'
... -- --update --auth-password 'NeuesDashboardPasswort'
```

---

## Speicherplanung & Datensicherheit

- Home Assistant legt Backups verschlüsselt als `.tar` auf der Freigabe ab. Wie groß ein Backup ist, hängt von Add-ons/Medien ab (typisch einige hundert MB bis wenige GB). Mit der empfohlenen Aufbewahrung (z. B. 3 Backups) sollte das Datenvolumen mindestens das 3–5-fache einer Backup-Größe fassen; Default **32 GB**, bei Medien/Add-ons mehr wählen (`--data-size 64` oder größer).
- **Für echten Ausfallschutz** sollte das Backup nicht auf derselben physischen Platte liegen wie Home Assistant: `--data-path /mnt/usb/ha-backup` auf einer USB-SSD/HDD liefert echten separaten Speicher und belastet den Proxmox-Storage nicht. Dieses Projekt ersetzt außerdem **kein** Proxmox-VM-Backup/PBS (für die HAOS-VM weiterhin vzdump/PBS nutzen) und ersetzt keine 3-2-1-Strategie (zweite Kopie, eine außer Haus).
- **Bind-Mount (`--data-path`):** Das Verzeichnis muss existieren bzw. dessen Elternverzeichnis (USB-Platte vorher mounten). Der Installer setzt die Besitzrechte für den unprivilegierten Container (UID-Mapping über `/etc/subuid`, üblich `100000`). Bei NFS-Mounts mit root-squash kann `chown` scheitern – dann Schreibrechte prüfen. Bei `--uninstall` werden Host-Daten **nie** gelöscht.
- **Samba-Sicherheit:** Nur SMB2/3 (Port 445, kein NetBIOS), kein Gastzugang, `hosts allow` auf HA-IP/Subnetz beschränkt. Für maximale Abschottung `--ha-ip 192.168.1.20` (einzelne HA-IP) oder im Dashboard eintragen. Keine Portfreigabe ins Internet.
- **Dashboard:** HTTP Basic Auth; Dashboard-Passwort nur als PBKDF2-SHA256-Hash gespeichert. `/health` ist öffentlich (Status/Version); `/api/status`, `/api/settings`, `/api/credentials` und alle Änderungen benötigen Anmeldung.
- **Zugangsdaten-Datei:** `/root/ha-backup-credentials.txt` (0600, nur root) wird von Installer, Dashboard-Helfer und `--update` benötigt (z. B. für die Zugangsdaten-Karte und für Updates ohne neue Passwörter). Bitte nicht löschen; Passwörter lassen sich jederzeit im Dashboard unter **Einstellungen** ändern.

---

## Update, Status, Uninstall

- **Update** über denselben veröffentlichten One-Liner mit `--update`. Es werden Code, Python-Abhängigkeiten, Units und der Helferdienst aktualisiert; Daten in `/srv/ha-backup`, Samba-Konfiguration, Zugangsdaten und im Dashboard geänderte Einstellungen (Share, SMB-Benutzer, Allowlist, Dashboard-Benutzer, Port, Ampelschwellen, Passwort-Hashes) bleiben erhalten (Konfig-/Credential-Hashes werden vorher/nachher verglichen). Ein gestoppter Container wird gestartet. Die Zusammenfassung gibt am Ende immer die aktuell gültigen Benutzer und Passwörter aus.
- **Status** zeigt Containerzustand, `habackup-web`/`smbd`/`habackup-ctl`, IP, Dashboard-URL, Health-Code, Freigabe, Backup-Anzahl/-Größe/neuestes Backup. Exit-Code 1, wenn Container aus oder ein Dienst inaktiv ist.
- **Uninstall** stoppt und entfernt den Container (`pct destroy --purge`). Bei einem Bind-Mount (`--data-path`) bleibt das Host-Verzeichnis erhalten und wird mit Hinweis gemeldet.

Typische Fehlerbilder:

| Symptom | Ursache / Lösung |
| --- | --- |
| Home Assistant meldet CIFS-Verbindung fehlgeschlagen | Server-IP/Freigabe/Benutzer/Passwort prüfen; `hosts allow` auf HA-IP setzen (Dashboard → Einstellungen → Samba oder `--update --ha-ip …`); SMB-Protokoll in HA auf „Auto (2.1+)“; `--status` prüfen (`smbd=active`) |
| `Kein Storage hat genug Platz für …` | Aufräumen, `--data-size` kleiner, `--data-path /mnt/usb/ha-backup` (USB-Platte) oder `--storage`/`--data-storage` explizit setzen |
| `Daten-Mount /srv/ha-backup fehlt` | `pct config <CTID>` / `mp0` prüfen; bei Bind-Mount Platte gemountet? |
| SMB-Selbsttest fehlgeschlagen | `pct exec <CTID> -- journalctl -u smbd -n 80`; Samba-Konfig mit `testparm -s` prüfen; im Dashboard eine Samba-Änderung mit gültigen Werten speichern (rollt bei Fehler zurück) |
| Dashboard-Passwort vergessen | Im Container als root neu setzen: `--update --auth-password 'Neu…'` |
| Dashboard meldet „Der Einstellungsdienst (habackup-ctl) ist nicht erreichbar“ | `pct exec <CTID> -- systemctl status habackup-ctl`; Socket `/run/habackup/ctl.sock` prüfen; `pct exec <CTID> -- systemctl restart habackup-ctl` |
| Update meldet „SMB-Benutzer ändern: bitte zusätzlich --smb-password angeben“ | Benutzerwechsel immer mit neuem Passwort: `--update --smb-user neu --smb-password '…'` (im Dashboard ist das automatisch Pflicht) |
| Port geändert, alte Adresse lädt nicht | Das Dashboard wechselt nach dem Neustart auf den neuen Port (Anzeige in der Zusammenfassung/`.env.runtime`); ggf. im Browser neue Adresse öffnen und neu anmelden |

---

## Tests & Verifikation

- **Backend (pytest):** 35 Tests – Auth/Hash, Statuslogik (Backup-Liste, Altersampel, Disk-Usage), API (401/200, Security-Header, Cache, Doku deaktiviert), Env-Konfiguration, Einstellungs-API (CSRF, Validierung, Samba/Dashboard/Limits/Port, Rollen- und Fehlerfälle), Helfer-Client.
  ```bash
  PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 python3 -m pytest app/backend -q
  ```
- **Mock-PVE-Harness:** 257 Checks – Help, `--print-inner` (Syntax/Substitution, Helfer-Installation, Socket-Warten), Options-Validierung, Storage-Wahl (Thin/Fallback/Bytes/voll/Daten zu groß/explizit), Template-Arch, VM-ID-Kollision, Install (Volume + `--data-path`), Passwort-Generierung, Allowlist, One-Liner-Formen, Idempotenz/`--force`, Update (Erhalt, gestoppt, neue Passwörter, Port, Share, Benutzer, HA-IP, Zugangsdaten in der Zusammenfassung), Status (läuft/gestoppt/fehlt), Uninstall (Bind-Daten bleiben), Fehlerkette/Verify-Fehler inkl. Helfer-Socket.
  ```bash
  bash harness/run.sh
  ```
- **Helferdienst-Tests:** 70 Checks – Validierungsregeln, Datei-Update/Erhalt von Kommentaren, Credentials/Env, Samba-Apply mit `smb.conf`-Rendering, Passwortwechsel, Rollback bei Selbsttest-Fehler, Dashboard-Auth, Limits, Port-Neustart-Planung, `smb.conf`-Template, systemd-`reset-failed`-Retry.
  ```bash
  python3 harness/test_ctl.py
  ```
- **UI-Check (Playwright):** 91 Checks – Login, falsches Passwort, Dashboard-Inhalte, Zugangsdaten-Karte (Maskierung/Anzeigen/Kopieren), Einstellungsseite (Formulare, Vorbefüllung, Client-Validierung, Limits-Save über den Helferdienst), Überläufe Mobile 320–430 px + Tablet 768 px + Desktop 1024–1920 px, Touch-Ziele ≥ 40 px, Inputs ≥ 16 px, `:focus-visible`, PWA-Manifest/Icons, Service Worker, Offline-Shell + Offline-Meldung, keine JS-Fehler; Screenshots für Übersicht (Desktop/Mobil) und Einstellungen.
  ```bash
  python3 harness/ui_check.py --url http://127.0.0.1:8080 --user admin --password '…' --screenshots-dir docs
  ```
- `bash -n` und `shellcheck -S warning` für Installer und gerendertes Inner-Script sind grün; `py_compile` für den Helferdienst.

### Live-Nachweis

**29.12.2026 – ProxSmartHome (Proxmox VE 9.1.1), Code-Stand `3bb8c0a` (App/Installer/Helfer v1.1.0)** – **frische interaktive Installation** über den exakt in diesem README stehenden One-Liner:

| Punkt | Ergebnis |
| --- | --- |
| Interaktiver Ablauf | One-Liner ohne Argumente ausgeführt; auf die Abfragen: Container-ID **Enter** (Default = nächste freie ID **100**), statische IP **Enter** (DHCP), Datenvolumen **`8`** GB, alternativer Datenpfad **Enter** (kein Bind-Mount), HA-IP/CIDR **`192.168.178.0/24`**, Root-Passwort **Enter** (generiert) → Installation **Exit 0**, keine Rückfrage hing, keine Fehlermeldung |
| Ausgabe am Ende | Hervorgehobener letzter Block **JETZT ANMELDEN – ZUGANGSDATEN** mit Dashboard-URL, Dashboard-Benutzer + Passwort, SMB-Server, Freigabe, Pfad, SMB-Benutzer + Passwort, Root-Benutzer + Root-Passwort (bei Neuinstallation); identische Werte in `/root/ha-backup-credentials.txt` (Modus 600, root) und in der Zugangsdaten-Karte des Dashboards |
| Container | CT **100** `habackup`, unprivileged, 1 vCPU / 512 MB RAM, `onboot: 1`, Features `nesting=1,keyctl=1`, DHCP **10.120.1.88**; Dashboard `http://10.120.1.88:8080/` |
| Storage | Automatische Wahl: **`local`** (dir) für rootfs 4 GB (`local:100/vm-100-disk-0.raw`) und Datenvolumen 8 GB (`local:100/vm-100-disk-1.raw`, `mp=/srv/ha-backup`). Der Thin-Pool `local-lvm` lag bei ~85 % Belegung und fiel damit korrekt unter die 25-%-Reserve-Regel; der dokumentierte Fallback auf `local` mit 2-GB-Reserve funktionierte |
| Dienste/API | `habackup-web`, `smbd`, `habackup-ctl` `active`/`enabled`; `/health` 200 (`version 1.1.0`); `/api/status`, `/api/settings`, `/api/credentials` ohne Login 401, mit Login 200; Settings: Allowlist `127.0.0.1 192.168.178.0/24`, Port 8080, Ampel 36/168 h |
| Samba | Loopback-Selbsttest per `smbclient` (put/ls/rm) **OK**; Zugriff über nicht erlaubte Container-IP abgelehnt; `hosts allow = 127.0.0.1 192.168.178.0/24`; Container erreicht Home Assistant unter `http://192.168.178.53:8123/` mit HTTP 200 |
| UI-Check frisch | **91/91** grün über SSH-Tunnel (`127.0.0.1:18080`): Login, Zugangsdaten-Karte (Werte maskiert/einblendbar/kopierbar), Einstellungsseite inkl. Limits-Save über UI→API→Helferdienst, Mobile 320–430 px, Tablet 768 px, Desktop 1024–1920 px, PWA/Service Worker/Offline; Screenshots `docs/preview.png`, `docs/preview-mobile.png`, `docs/preview-settings.png` von dieser Instanz |
| Backups | Drei Demo-Dateien für Backup-Liste/Screenshots direkt in `/srv/ha-backup` angelegt; danach entfernt → Dashboard „Noch kein Backup“, Health `empty`, Share leer |
| Status/Update | Dokumentierter `--status` **ohne CTID**: „Container 100 (habackup) automatisch gefunden“, **Exit 0**, alle drei Dienste aktiv. Dokumentierter `--update` **ohne CTID**: **Exit 0**, SHA-256 von `smb.conf` und Credentials-Datei unverändert, Daten erhalten, `JETZT ANMELDEN – ZUGANGSDATEN`-Block erneut ausgegeben |
| Einstellungen (Funktionstests) | Auf dem frischen CT 100 per UI-Check: Zugangsdaten-Karte und Limits-Save über UI→Helferdienst. Die vollständigen Schreibtest (Allowlist via UI+API, SMB-Passwort, Share-Name, SMB-Benutzer anlegen/entfernen, Dashboard-Passwort, Port 8080→8081→8080) liefen am 27.12.2026 auf dem damaligen Test-CT 123 mit demselben v1.1.0-Code und waren alle grün |

**Im Zuge des Umbaus/Live-Tests gefundene und behobene Fehler:**
1. `chown -R` über das frisch formatierte Datenvolumen scheiterte im unprivilegierten LXC an `lost+found` → Mountpunkt einzeln chownen, Inhalt mit `! -name lost+found`, Samba blendet `lost+found` per `veto files` aus (`a274767`).
2. Anführungszeichen um `HB_ALLOW` in `.env.runtime` landeten in `smb.conf` und SMB-Selbsttest ohne Retry → Quotes beim Lesen entfernen, ohne Quotes schreiben, Selbsttest bis zu 8× (`a274767`).
3. Mehrere Samba-Änderungen in kurzer Folge liefen in systemds `start-limit-hit` für `smbd`; der Helferdienst setzt jetzt vor jedem Neustart mit `systemctl reset-failed smbd` den Startzähler zurück und versucht es einmal erneut (`bffd6f5`).

**Noch offen (manueller Schritt in Home Assistant):** Netzwerkspeicher unter *Einstellungen → System → Speicher → Speicher hinzufügen* (CIFS, Server `10.120.1.88`, Freigabe `habackup`, Nutzung **Backup**, Benutzer `habackup`, Passwort aus der Zugangsdaten-Karte bzw. Installer-Zusammenfassung) eintragen, unter *Backups → Backup-Einstellungen → Orte* aktivieren, manuelles Backup starten und einmal einen Restore testen. Ein HA-Login/Token lag nicht vor; der Test-Container **CT 100** bleibt auf ProxSmartHome laufen, bis Phil ihn behalten oder mit `--uninstall --yes` entfernen möchte.

---

## Was das Projekt bewusst nicht ist

- Kein Ersatz für Proxmox-Backups der HAOS-VM (vzdump/PBS) und keine 3-2-1-Automatik.
- Kein Web-Frontend zum Bearbeiten/Löschen von Backup-Dateien – dafür ist Home Assistant zuständig.
- Kein NFS-Server (Samba/CIFS ist der zuverlässige Weg im unprivilegierten LXC; Home Assistant unterstützt CIFS nativ).
- Kein TLS-Terminator und keine Benutzerverwaltung mit mehreren Konten – ein Dashboard-Login, für HTTPS bitte Reverse Proxy davor.
- Container-ID, IP, CPU/RAM, Storage und Root-Passwort werden weiterhin auf dem Proxmox-Host verwaltet (Installer); die App-Einstellungen laufen über das Dashboard.

## Lizenz

MIT – siehe [LICENSE](LICENSE).
