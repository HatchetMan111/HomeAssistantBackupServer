#!/usr/bin/env bash
# =============================================================================
#  HA Backup Server – Proxmox VE One-Liner Installer (Community-Scripts-Stil)
#  Repo:   https://github.com/HatchetMan111/HomeAssistantBackupServer
#
#  Erstellt einen unprivilegierten LXC (Debian 13) und richtet darin ein
#  Backup-Ziel für Home Assistant ein:
#    - Samba-Freigabe (SMB2/3, Port 445) auf /srv/ha-backup als eigenes
#      Datenvolumen (oder Bind-Mount eines Host-Pfads, z. B. USB-Platte)
#    - Web-Dashboard (FastAPI + React/Vite, Port 8080) mit Speicherbelegung,
#      Backup-Liste, Alter des letzten Backups und HA-Einrichtungshilfe
#    - Home Assistant bindet die Freigabe nativ als Netzwerkspeicher mit
#      Nutzung „Backup“ ein (Einstellungen → System → Speicher).
#
#  Aufruf (auf dem Proxmox-Host, als root):
#      bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh)"
#
#  Optionen (hinter dem schließenden Anführungszeichen):
#      --id 150 --ip 192.168.1.50/24 --gateway 192.168.1.1
#      --data-size 64 --data-storage local-lvm
#      --data-path /mnt/usb/ha-backup      (USB-Platte/NAS statt PVE-Volume)
#      --ha-ip 192.168.1.20                (nur diese HA-IP darf auf Samba)
#      --update | --status | --uninstall [--yes] | --force | --debug
# =============================================================================
# shellcheck disable=SC1111
set -Eeuo pipefail

# ── Konfiguration ────────────────────────────────────────────────────────────
APP_NAME="HA Backup Server"
APP_SLUG="habackup"
SERVICE_NAME="habackup-web"
SMB_SERVICE="smbd"
INSTALLER_VERSION="1.1.0"

# Env-Vorgaben erkennen, bevor Defaults gesetzt werden (für Update-Erhalt).
ENV_PORT="${PORT:-}"
ENV_SHARE_NAME="${SHARE_NAME:-}"
ENV_SMB_USER="${SMB_USER:-}"
ENV_AUTH_USER="${AUTH_USER:-}"
ENV_HA_IP="${HA_IP:-}"

APP_PORT="${PORT:-8080}"
SHARE_NAME="${SHARE_NAME:-habackup}"
SMB_USER="${SMB_USER:-habackup}"
AUTH_USER="${AUTH_USER:-admin}"
HA_IP="${HA_IP:-}"
DATA_SIZE="${DATA_SIZE:-32}"
DATA_STORAGE="${DATA_STORAGE:-}"
DATA_PATH="${DATA_PATH:-}"
SMB_PASSWORD="${SMB_PASSWORD:-}"
AUTH_PASSWORD="${AUTH_PASSWORD:-}"
REPO_URL="${REPO_URL:-https://github.com/HatchetMan111/HomeAssistantBackupServer}"
REPO_BRANCH="${REPO_BRANCH:-main}"
RAW_URL="${RAW_URL:-https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh}"
INSTALL_DIR="/opt/habackup"
DATA_DIR="/srv/ha-backup"
HEALTH_PATH="/health"

DEFAULT_CPU=1        # Samba + kleines FastAPI-Dashboard
DEFAULT_RAM=512      # MB
DEFAULT_DISK=4       # GB Rootfs (Debian + Samba + Python-venv + Code)
DEFAULT_SWAP=512     # MB
DEFAULT_BRIDGE="vmbr0"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"

# ── Zustand ──────────────────────────────────────────────────────────────────
CTID="${CTID:-}"
CPU="${CPU:-$DEFAULT_CPU}"
RAM="${RAM:-$DEFAULT_RAM}"
DISK="${DISK:-$DEFAULT_DISK}"
SWAP="${SWAP:-$DEFAULT_SWAP}"
BRIDGE="${BRIDGE:-$DEFAULT_BRIDGE}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
CT_PASSWORD="${CT_PASSWORD:-}"
STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-}"
TEMPLATE_VOLID=""
CT_IP=""
ALLOW_LIST=""
NON_INTERACTIVE=0
ASSUME_YES=0
FORCE=0
ACTION="install"
CURRENT_STAGE="Initialisierung"
PORT_EXPLICIT=0; [[ -n "$ENV_PORT" ]] && PORT_EXPLICIT=1
SHARE_EXPLICIT=0; [[ -n "$ENV_SHARE_NAME" ]] && SHARE_EXPLICIT=1
SMB_USER_EXPLICIT=0; [[ -n "$ENV_SMB_USER" ]] && SMB_USER_EXPLICIT=1
AUTH_USER_EXPLICIT=0; [[ -n "$ENV_AUTH_USER" ]] && AUTH_USER_EXPLICIT=1
HA_IP_EXPLICIT=0; [[ -n "$ENV_HA_IP" ]] && HA_IP_EXPLICIT=1
LOG_FILE="/tmp/habackup-install.log"
INNER_FILE=""
ENV_FILE_TMP=""

# ── Ausgabe ──────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }

die() {
  msg_err "$*"
  exit 1
}

cleanup() {
  [[ -n "$INNER_FILE" && -f "$INNER_FILE" ]] && rm -f "$INNER_FILE" || true
  [[ -n "$ENV_FILE_TMP" && -f "$ENV_FILE_TMP" ]] && rm -f "$ENV_FILE_TMP" || true
}

on_error() {
  local exit_code=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf 'Log       : %s\n' "$LOG_FILE"
    printf '================================================\n'
  } >&2
  if [[ -f "$LOG_FILE" ]]; then
    printf 'Letzte Log-Zeilen:\n' >&2
    tail -n 25 "$LOG_FILE" >&2 || true
  fi
  if [[ -n "${CTID:-}" ]] && pct status "$CTID" &>/dev/null; then
    printf '\n---- Diagnose Container %s ----\n' "$CTID" >&2
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 | tail -n 20 >&2 || true
    pct exec "$CTID" -- systemctl status "$SMB_SERVICE" --no-pager -l 2>&1 | tail -n 15 >&2 || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 50 --no-pager 2>&1 | tail -n 50 >&2 || true
  fi
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
trap cleanup EXIT

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE (Installer v${INSTALLER_VERSION})

  bash habackup.sh [Optionen]

Erstellt einen LXC mit Samba-Backup-Share für Home Assistant und einem
Status-Dashboard. Home Assistant bindet die Freigabe unter
Einstellungen → System → Speicher als Samba/Windows (CIFS) mit Nutzung
„Backup“ ein.

Optionen:
  --id <CTID>            Container-ID (Default: nächste freie ID)
  --data-size <GB>       Größe des Backup-Datenvolumens (Default: ${DATA_SIZE} GB)
  --data-storage <Name>  Storage für das Datenvolumen (Default: automatisch)
  --data-path <Pfad>     Host-Verzeichnis per Bind-Mount nutzen, z. B. /mnt/usb/ha-backup
                         (kein PVE-Datenvolumen; USB-Platte/NAS vorher mounten)
  --ha-ip <IP/CIDR>      nur diese HA-IP/CIDR darf auf Samba zugreifen
                         (Default: gesamtes /24-Subnetz des Containers)
  --share <Name>         SMB-Freigabename (Default: ${SHARE_NAME}; später im Dashboard änderbar)
  --smb-user <Name>      SMB-Benutzer (Default: ${SMB_USER}; später im Dashboard änderbar)
  --smb-password <PW>    SMB-Passwort (Default: automatisch generiert; 4–128 Zeichen)
  --port <Port>          Dashboard-Port (Default: ${APP_PORT}, Env PORT; später änderbar)
  --auth-user <Name>     Dashboard-Benutzer (Default: ${AUTH_USER})
  --auth-password <PW>   Dashboard-Passwort (Default: automatisch generiert)
  --cores <N>            vCPU-Kerne (Default: ${DEFAULT_CPU})
  --memory <MB>          RAM in MB (Default: ${DEFAULT_RAM})
  --disk <GB>            Rootfs-Größe in GB (Default: ${DEFAULT_DISK})
  --storage <Name>       Storage für rootfs (Default: automatisch, Thin-Pool bevorzugt)
  --template-storage <N> Storage für das LXC-Template (Default: automatisch)
  --bridge <Name>        Netzwerk-Bridge (Default: ${DEFAULT_BRIDGE})
  --ip <CIDR>            statische IP statt DHCP, z. B. 192.168.1.50/24
  --gateway <IP>         Gateway zur statischen IP
  --password <PW>        Root-Passwort des Containers (Default: automatisch generiert)
  --update               Vorhandene Installation aktualisieren (Konfig/Passwörter/Daten bleiben)
  --status               Zustand, Dienste, Belegung und letzte Backups anzeigen
  --uninstall            Vorhandene Installation entfernen (mit --yes ohne Rückfrage)
  --force                Vorhandenen habackup-Container an derselben ID neu aufsetzen
  --yes, -y              Rückfragen automatisch mit ja beantworten
  --debug                Bash-Trace (set -x) für vollständige Fehlersuche
  --non-interactive      Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  --print-inner          Nur das Container-Setup-Skript ausgeben (für Tests)
  -h, --help             Diese Hilfe

Umgebungsvariablen (Alternativen zu Flags):
  CTID CPU RAM DISK SWAP BRIDGE STATIC_IP GATEWAY CT_PASSWORD STORAGE
  TEMPLATE_STORAGE DATA_SIZE DATA_STORAGE DATA_PATH HA_IP SHARE_NAME SMB_USER
  SMB_PASSWORD AUTH_USER AUTH_PASSWORD PORT

Was der Installer macht:
  Template prüfen/laden → Storage/Platz prüfen (Rootfs + Datenvolumen) →
  unprivilegierter LXC (onboot=1) mit separatem Daten-Mount → Debian-Pakete,
  Samba-User/Config, Python-venv (FastAPI/uvicorn), vorgebautes React-Frontend
  → systemd-Services inkl. Einstellungsdienst (habackup-ctl) → SMB-Selbsttest →
  Healthcheck → Zusammenfassung mit Benutzer + Passwort am Ende.

Alles Weitere im Dashboard (Port ${APP_PORT}) unter „Einstellungen“:
  Samba-Freigabe, SMB-Benutzer/Passwort, erlaubte HA-IPs, Dashboard-Zugang,
  Ampelschwellen und Dashboard-Port – ohne SSH.

Home Assistant danach:
  Einstellungen → System → Speicher → Speicher hinzufügen
  Typ „Samba/Windows (CIFS)“, Nutzung „Backup“, Server/Share/Benutzer/Passwort
  aus der Zusammenfassung. Danach unter Backups → Backup-Einstellungen → Orte
  aktivieren und ein Backup starten.
EOF
}

# ── Argumente ────────────────────────────────────────────────────────────────
# `bash -c "$(wget …)" --id 150` setzt $0 auf "--id" (und $1 auf "150") –
# `bash -c "$(wget …)" -- --update` setzt $0 auf "--" und $1 auf "--update".
# Copy-Paste kann ein überzähliges Anführungszeichen hinterlassen.
need_val() { # <option> <wert-oder-leer>
  local opt=$1 val=${2:-}
  if [[ -z "$val" || "$val" == --* ]]; then
    msg_err "Option ${opt} benötigt einen Wert."
    exit 1
  fi
  printf '%s' "$val"
}

parse_args() {
  local -a args=("$@")
  if [[ "$0" == -* && "$0" != "--" ]]; then
    args=("$0" "${args[@]}")
  fi
  local i=0 arg val
  while ((i < ${#args[@]})); do
    arg=${args[$i]}
    case "$arg" in
      ""|"--"|"\""|"'") ;;
      --update)          ACTION="update" ;;
      --status)          ACTION="status" ;;
      --uninstall)       ACTION="uninstall" ;;
      --yes|-y)          ASSUME_YES=1 ;;
      --debug|-x)        set -x ;;
      --non-interactive) NON_INTERACTIVE=1 ;;
      --force)           FORCE=1 ;;
      --print-inner)     ACTION="print-inner" ;;
      --id|--ctid)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); CTID="$val" ;;
      --id=*|--ctid=*)   CTID="${arg#*=}" ;;
      --data-size)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); DATA_SIZE="$val" ;;
      --data-size=*)     DATA_SIZE="${arg#*=}" ;;
      --data-storage)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); DATA_STORAGE="$val" ;;
      --data-storage=*)  DATA_STORAGE="${arg#*=}" ;;
      --data-path)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); DATA_PATH="$val" ;;
      --data-path=*)     DATA_PATH="${arg#*=}" ;;
      --ha-ip)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); HA_IP="$val"; HA_IP_EXPLICIT=1 ;;
      --ha-ip=*)         HA_IP="${arg#*=}"; HA_IP_EXPLICIT=1 ;;
      --share)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); SHARE_NAME="$val"; SHARE_EXPLICIT=1 ;;
      --share=*)         SHARE_NAME="${arg#*=}"; SHARE_EXPLICIT=1 ;;
      --smb-user)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); SMB_USER="$val"; SMB_USER_EXPLICIT=1 ;;
      --smb-user=*)      SMB_USER="${arg#*=}"; SMB_USER_EXPLICIT=1 ;;
      --smb-password)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); SMB_PASSWORD="$val" ;;
      --smb-password=*)  SMB_PASSWORD="${arg#*=}" ;;
      --port)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); APP_PORT="$val"; PORT_EXPLICIT=1 ;;
      --port=*)          APP_PORT="${arg#*=}"; PORT_EXPLICIT=1 ;;
      --auth-user)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); AUTH_USER="$val"; AUTH_USER_EXPLICIT=1 ;;
      --auth-user=*)     AUTH_USER="${arg#*=}"; AUTH_USER_EXPLICIT=1 ;;
      --auth-password)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); AUTH_PASSWORD="$val" ;;
      --auth-password=*) AUTH_PASSWORD="${arg#*=}" ;;
      --cores|--cpu)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); CPU="$val" ;;
      --cores=*|--cpu=*) CPU="${arg#*=}" ;;
      --memory|--ram)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); RAM="$val" ;;
      --memory=*|--ram=*) RAM="${arg#*=}" ;;
      --disk)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); DISK="$val" ;;
      --disk=*)          DISK="${arg#*=}" ;;
      --storage)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); STORAGE="$val" ;;
      --storage=*)       STORAGE="${arg#*=}" ;;
      --template-storage)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); TEMPLATE_STORAGE="$val" ;;
      --template-storage=*) TEMPLATE_STORAGE="${arg#*=}" ;;
      --bridge)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); BRIDGE="$val" ;;
      --bridge=*)        BRIDGE="${arg#*=}" ;;
      --ip)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); STATIC_IP="$val" ;;
      --ip=*)            STATIC_IP="${arg#*=}" ;;
      --gateway)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); GATEWAY="$val" ;;
      --gateway=*)       GATEWAY="${arg#*=}" ;;
      --password)
        val=$(need_val "$arg" "${args[$((i + 1))]:-}"); i=$((i + 1)); CT_PASSWORD="$val" ;;
      --password=*)      CT_PASSWORD="${arg#*=}" ;;
      -h|--help)         usage; exit 0 ;;
      *)
        if [[ "$arg" =~ ^[0-9]+$ && -z "$CTID" ]]; then
          CTID="$arg"
        else
          msg_err "Unbekannte Option: $arg"; usage; exit 1
        fi
        ;;
    esac
    i=$((i + 1))
  done
  if [[ -n "$DATA_PATH" && "$DATA_PATH" != "/" ]]; then
    DATA_PATH="${DATA_PATH%/}"
  fi
  validate_options
}

# ── Validierung ──────────────────────────────────────────────────────────────
validate_secret() { # <wert> <name>
  local value=$1 name=$2
  if (( ${#value} < 4 || ${#value} > 128 )) || ! [[ "$value" =~ ^[A-Za-z0-9._@+=:,/-]+$ ]]; then
    msg_err "${name}: 4–128 Zeichen aus a–z, A–Z, 0–9 und . _ @ + = : , / - (keine Leerzeichen, Prozent- oder Anführungszeichen)."
    return 1
  fi
  return 0
}

validate_ipv4() {
  local value=$1 part
  [[ "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local IFS='.'
  local -a octets=()
  read -r -a octets <<< "$value"
  for part in "${octets[@]}"; do
    [[ "$part" =~ ^[0-9]{1,3}$ ]] || return 1
    ((10#$part <= 255)) || return 1
  done
  return 0
}

validate_ipv4_or_cidr() {
  local value=$1 ip prefix
  [[ "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]] || return 1
  ip="${value%%/*}"
  validate_ipv4 "$ip" || return 1
  if [[ "$value" == */* ]]; then
    prefix="${value#*/}"
    [[ "$prefix" =~ ^[0-9]{1,2}$ ]] || return 1
    ((10#$prefix <= 32)) || return 1
  fi
  return 0
}

validate_data_path() {
  local p=$1
  [[ "$p" == /* ]] || { msg_err "Datenpfad muss absolut sein: ${p}"; return 1; }
  [[ "$p" != "/" ]] || { msg_err "Datenpfad darf nicht / sein."; return 1; }
  [[ "$p" =~ ^/[A-Za-z0-9._/-]+$ ]] || {
    msg_err "Datenpfad enthält ungültige Zeichen (erlaubt: a–z, A–Z, 0–9, . _ / -): ${p}"
    return 1
  }
  if [[ "/$p/" == *"/../"* ]]; then
    msg_err "Datenpfad darf kein '..' enthalten."
    return 1
  fi
  case "$p" in
    /etc|/etc/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|/boot|/boot/*|/var/lib/vz|/var/lib/vz/*|/usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*)
      msg_err "Datenpfad '${p}' liegt in einem geschützten Systembereich."
      return 1
      ;;
  esac
  return 0
}

validate_options() {
  if ! [[ "$APP_PORT" =~ ^[0-9]+$ ]] || ((APP_PORT < 1 || APP_PORT > 65535)); then
    msg_err "Ungültiger Port: ${APP_PORT} (1–65535)"
    exit 1
  fi
  if ! [[ "$CPU" =~ ^[0-9]+$ ]] || ((CPU < 1 || CPU > 128)); then
    msg_err "Ungültige CPU-Anzahl: ${CPU} (1–128)"
    exit 1
  fi
  if ! [[ "$RAM" =~ ^[0-9]+$ ]] || ((RAM < 256 || RAM > 1048576)); then
    msg_err "Ungültiger RAM-Wert: ${RAM} MB (256–1048576)"
    exit 1
  fi
  if ! [[ "$DISK" =~ ^[0-9]+$ ]] || ((DISK < 2 || DISK > 10000)); then
    msg_err "Ungültige Disk-Größe: ${DISK} GB (2–10000)"
    exit 1
  fi
  if ! [[ "$SWAP" =~ ^[0-9]+$ ]] || ((SWAP > 1048576)); then
    msg_err "Ungültiger Swap-Wert: ${SWAP} MB (0–1048576)"
    exit 1
  fi
  if ! [[ "$DATA_SIZE" =~ ^[0-9]+$ ]] || ((DATA_SIZE < 1 || DATA_SIZE > 100000)); then
    msg_err "Ungültige Datengröße: ${DATA_SIZE} GB (1–100000)"
    exit 1
  fi
  if ! [[ "$SHARE_NAME" =~ ^[A-Za-z0-9._-]{1,40}$ ]]; then
    msg_err "Ungültiger Share-Name '${SHARE_NAME}' (a–z, A–Z, 0–9, . _ -, max. 40 Zeichen)."
    exit 1
  fi
  if ! [[ "$SMB_USER" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || [[ "$SMB_USER" == "root" ]]; then
    msg_err "Ungültiger SMB-Benutzer '${SMB_USER}' (a–z, 0–9, _ -, klein, max. 31 Zeichen, nicht root)."
    exit 1
  fi
  if ! [[ "$AUTH_USER" =~ ^[A-Za-z0-9._-]{1,64}$ ]]; then
    msg_err "Ungültiger Dashboard-Benutzer '${AUTH_USER}' (a–z, A–Z, 0–9, . _ -, max. 64 Zeichen)."
    exit 1
  fi
  if [[ -n "$SMB_PASSWORD" ]]; then
    validate_secret "$SMB_PASSWORD" "--smb-password" || exit 1
  fi
  if [[ -n "$AUTH_PASSWORD" ]]; then
    validate_secret "$AUTH_PASSWORD" "--auth-password" || exit 1
  fi
  if [[ -n "$HA_IP" ]] && ! validate_ipv4_or_cidr "$HA_IP"; then
    msg_err "Ungültige HA-IP/CIDR: ${HA_IP} (Beispiel: 192.168.1.20 oder 192.168.1.0/24)"
    exit 1
  fi
  if [[ -n "$DATA_PATH" ]]; then
    validate_data_path "$DATA_PATH" || exit 1
  fi
  if [[ -n "$STATIC_IP" ]]; then
    [[ "$STATIC_IP" == */* ]] || {
      msg_err "Statische IP bitte als CIDR angeben, z. B. 192.168.1.50/24"
      exit 1
    }
    validate_ipv4_or_cidr "$STATIC_IP" || {
      msg_err "Ungültige statische IP: ${STATIC_IP}"
      exit 1
    }
  fi
  if [[ -n "$GATEWAY" ]] && ! validate_ipv4 "$GATEWAY"; then
    msg_err "Ungültiges Gateway: ${GATEWAY}"
    exit 1
  fi
  if [[ -n "$CTID" ]] && ! [[ "$CTID" =~ ^[0-9]+$ ]]; then
    msg_err "CTID muss numerisch sein: ${CTID}"
    exit 1
  fi
  return 0
}
parse_args "$@"

# ── Logging / Root ───────────────────────────────────────────────────────────
setup_logging() {
  : > "$LOG_FILE" 2>/dev/null || true
  exec > >(tee -a "$LOG_FILE") 2>&1
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || {
    msg_err "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
    exit 1
  }
  command -v pct >/dev/null || {
    msg_err "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
    exit 1
  }
}

# ── Interaktion ──────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if ((NON_INTERACTIVE)); then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer </dev/tty
  else
    read -erp "${prompt}: " answer </dev/tty
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
  local prompt=$1 default=${2:-n} answer=""
  if ((NON_INTERACTIVE)); then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer </dev/tty
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

# ── Container-Helfer ─────────────────────────────────────────────────────────
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}

validate_ctid() {
  local id=$1
  [[ "$id" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; return 1; }
  ((id >= 100 && id <= 999999999)) || {
    msg_err "CTID muss zwischen 100 und 999999999 liegen."
    return 1
  }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    msg_err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

# SIGPIPE-sicher (kein `pct status | grep -q` unter pipefail).
container_running() {
  local st
  st=$(pct status "$CTID" 2>/dev/null) || return 1
  [[ "$st" == *running* ]]
}

# PVE 9.1 kennt bei `pct stop` kein --timeout (Parse-Fehler) → ohne Option stoppen und warten.
stop_container() {
  container_running || return 0
  msg_info "Stoppe Container ${CTID} …"
  pct stop "$CTID" >/dev/null 2>&1 || true
  local i
  for ((i = 1; i <= 30; i++)); do
    container_running || return 0
    sleep 1
  done
  return 0
}

ct_hostname_of() {
  pct config "$1" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2; exit}' || true
}

resolve_existing_ctid() {
  if [[ -n "$CTID" ]]; then
    pct status "$CTID" &>/dev/null || {
      msg_err "Container ${CTID} existiert nicht."
      exit 1
    }
    local hn=""
    hn=$(ct_hostname_of "$CTID" || true)
    if [[ -n "$hn" && "$hn" != "$APP_SLUG" ]]; then
      msg_err "Container ${CTID} gehört nicht zu ${APP_NAME} (Hostname: ${hn}) – Abbruch."
      exit 1
    fi
    return 0
  fi
  local id=""
  id=$(pct list 2>/dev/null | awk -v n="$APP_SLUG" 'NR > 1 { for (i = 2; i <= NF; i++) if ($i == n) { print $1; exit } }') || true
  if [[ -z "$id" ]]; then
    local cid hn
    while read -r cid; do
      [[ "$cid" =~ ^[0-9]+$ ]] || continue
      hn=$(ct_hostname_of "$cid")
      if [[ "$hn" == "$APP_SLUG" ]]; then id="$cid"; break; fi
    done < <(pct list 2>/dev/null | awk 'NR > 1 {print $1}')
  fi
  if [[ -n "$id" ]]; then
    CTID="$id"
    msg_info "Container ${CTID} (${APP_SLUG}) automatisch gefunden"
    return 0
  fi
  if ((NON_INTERACTIVE)); then
    msg_err "Kein Container für '${APP_SLUG}' gefunden – CTID=<id> setzen."
    exit 1
  fi
  ask "Container-ID der bestehenden Installation" "" CTID
  [[ -n "$CTID" ]] || { msg_err "Keine Container-ID angegeben."; exit 1; }
  pct status "$CTID" &>/dev/null || { msg_err "Container ${CTID} existiert nicht."; exit 1; }
}

read_ct_env() { # <KEY>
  local key=$1 value=""
  [[ "$key" =~ ^[A-Z_]+$ ]] || return 1
  value=$(pct exec "$CTID" -- bash -c "grep -E '^${key}=' '${INSTALL_DIR}/.env.runtime' 2>/dev/null | tail -n 1 | cut -d= -f2-" 2>/dev/null || true)
  value="${value%$'\r'}"
  # Ältere Installationen schrieben HB_ALLOW in Anführungszeichen – beim Lesen entfernen.
  if [[ "$value" == \"*\" ]]; then
    value="${value#\"}"
    value="${value%\"}"
  fi
  printf '%s' "$value"
}

read_ct_creds() { # <KEY>
  local key=$1
  [[ "$key" =~ ^[A-Z_]+$ ]] || return 1
  pct exec "$CTID" -- bash -c "grep -E '^${key}=' /root/ha-backup-credentials.txt 2>/dev/null | tail -n 1 | cut -d= -f2-" 2>/dev/null || true
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
STORAGE_ROWS=()
load_storage_rows() {
  mapfile -t STORAGE_ROWS < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4 + 0
      avail = $(NF-1) + 0
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }')
  if [[ ${#STORAGE_ROWS[@]} -eq 0 ]]; then
    msg_err "pvesm status --content rootdir liefert keine aktiven Storages."
    exit 1
  fi
}

storage_row_for() { # <name> → "type total avail" (rc 1 wenn nicht vorhanden)
  local want=$1 row name type total avail
  for row in "${STORAGE_ROWS[@]}"; do
    read -r name type total avail <<< "$row"
    if [[ "$name" == "$want" ]]; then
      printf '%s %s %s\n' "$type" "$total" "$avail"
      return 0
    fi
  done
  return 1
}

storage_summary() {
  local row name type total avail summary=""
  for row in "${STORAGE_ROWS[@]}"; do
    read -r name type total avail <<< "$row"
    summary+="${name} ${avail} GB frei, "
  done
  printf '%s' "${summary%, }"
}

# pick_storage_for <need_gb> <label> <outvar> [reserved_storage] [reserved_gb]
pick_storage_for() {
  local need=$1 label=$2 outvar=$3 res_store=${4:-} res_gb=${5:-0}
  local row name type total avail same eff reserve fits
  local thin_pick="" thin_avail="" other_pick="" other_avail=""
  for row in "${STORAGE_ROWS[@]}"; do
    read -r name type total avail <<< "$row"
    same=0
    [[ -n "$res_store" && "$name" == "$res_store" ]] && same=1
    eff=$(LC_ALL=C awk -v a="$avail" -v g="$res_gb" -v s="$same" 'BEGIN { a += 0; g += 0; if (s == 1) a -= g; if (a < 0) a = 0; printf "%.1f", a }')
    case "$type" in
      lvmthin|zfspool|btrfs)
        # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
        reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$eff" -v d="$need" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        if [[ "$fits" == "1" && -z "$thin_pick" ]]; then thin_pick="$name"; thin_avail="$eff"; fi
        ;;
      dir|lvm)
        # Andere Storages brauchen die Disk-Größe plus 2 GB Sicherheitsreserve.
        reserve=2
        fits=$(LC_ALL=C awk -v a="$eff" -v d="$need" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        if [[ "$fits" == "1" && -z "$other_pick" ]]; then other_pick="$name"; other_avail="$eff"; fi
        ;;
    esac
  done
  local pick="" pick_avail=""
  if [[ -n "$thin_pick" ]]; then pick="$thin_pick"; pick_avail="$thin_avail"; fi
  if [[ -z "$pick" && -n "$other_pick" ]]; then pick="$other_pick"; pick_avail="$other_avail"; fi
  if [[ -z "$pick" ]]; then
    msg_err "Kein Storage hat genug Platz für ${label} (${need} GB; Thin-Pools brauchen 25 %/min. 5 GB Reserve, andere 2 GB)."
    msg_info "Verfügbar: $(storage_summary)"
    msg_info "Optionen: --data-size kleiner wählen, --data-path /mnt/usb/ha-backup (USB-Platte) nutzen, --storage/--data-storage setzen oder aufräumen."
    exit 1
  fi
  printf -v "$outvar" '%s' "$pick"
  msg_info "${label}-Storage automatisch gewählt: ${pick} (${pick_avail} GB frei)"
}

select_storages() {
  CURRENT_STAGE="Storage-Auswahl"
  load_storage_rows
  if [[ -n "$STORAGE" ]]; then
    if ! storage_row_for "$STORAGE" >/dev/null; then
      msg_err "Storage '${STORAGE}' existiert nicht oder unterstützt kein rootdir."
      exit 1
    fi
    msg_warn "Storage '${STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
  else
    pick_storage_for "$DISK" "Rootfs" "STORAGE"
  fi
  if [[ -n "$DATA_PATH" ]]; then
    DATA_STORAGE=""
    msg_info "Datenverzeichnis: Host-Pfad ${DATA_PATH} (Bind-Mount nach ${DATA_DIR})"
  elif [[ -n "$DATA_STORAGE" ]]; then
    if ! storage_row_for "$DATA_STORAGE" >/dev/null; then
      msg_err "Data-Storage '${DATA_STORAGE}' existiert nicht oder unterstützt kein rootdir."
      exit 1
    fi
    msg_warn "Data-Storage '${DATA_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
  else
    pick_storage_for "$DATA_SIZE" "Datenvolumen" "DATA_STORAGE" "$STORAGE" "$DISK"
  fi
}

prepare_data_path() {
  [[ -n "$DATA_PATH" ]] || return 0
  local parent base subuid
  parent=$(dirname "$DATA_PATH")
  if [[ ! -d "$parent" ]]; then
    msg_err "Übergeordnetes Verzeichnis '${parent}' existiert nicht. USB-Platte/NAS zuerst mounten und dann --data-path angeben."
    exit 1
  fi
  mkdir -p "$DATA_PATH"
  [[ -d "$DATA_PATH" ]] || { msg_err "'${DATA_PATH}' ist kein Verzeichnis."; exit 1; }
  base=100000
  subuid=$(awk -F: '$1 == "root" { print $2; exit }' /etc/subuid 2>/dev/null || true)
  if [[ "$subuid" =~ ^[0-9]+$ ]]; then base="$subuid"; fi
  if [[ -n "$(ls -A "$DATA_PATH" 2>/dev/null || true)" ]]; then
    msg_info "Übernehme Besitzrechte im bestehenden Datenverzeichnis ${DATA_PATH} für den unprivilegierten Container (UID ${base}) …"
  fi
  if ! chown -R "${base}:${base}" "$DATA_PATH"; then
    msg_warn "chown auf ${DATA_PATH} fehlgeschlagen – Schreibrechte für Samba im Container prüfen."
  fi
  msg_ok "Datenverzeichnis vorbereitet: ${DATA_PATH}"
}

# ── Template ─────────────────────────────────────────────────────────────────
choose_template_storage() {
  [[ -n "$TEMPLATE_STORAGE" ]] && return 0
  local candidates
  candidates=$(pvesm status --content vztmpl 2>/dev/null | awk 'NR>1 && $3=="active" {print $1}') || true
  if [[ " ${candidates} " == *" local "* ]]; then
    TEMPLATE_STORAGE="local"
  elif [[ -n "$candidates" ]]; then
    TEMPLATE_STORAGE=$(printf '%s\n' "$candidates" | head -n1)
  else
    TEMPLATE_STORAGE="local"
  fi
}

select_template() {
  CURRENT_STAGE="Template"
  choose_template_storage
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

  local arch tpl="" version
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  for version in "$DEFAULT_OS_VERSION" 12; do
    tpl=$(pveam available --section system 2>/dev/null \
      | LC_ALL=C awk -v p="^${DEFAULT_OS}-${version}-standard_" -v a="_${arch}.tar" \
          '$2 ~ p && index($2, a) {print $2}' \
      | sort -V | tail -n1 || true)
    [[ -n "$tpl" ]] && break
  done
  [[ -n "$tpl" ]] || {
    msg_err "Kein Template ${DEFAULT_OS}-standard (${arch}) verfügbar."
    exit 1
  }

  msg_info "Lade/Prüfe Template ${tpl} in ${TEMPLATE_STORAGE}"
  pveam download "$TEMPLATE_STORAGE" "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID=$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
    {
      line = $0
      sub(/^.*\//, "", line)
      sub(/[[:space:]].*$/, "", line)
      if (line == b) { print $1; exit }
    }') || true
  if [[ -z "$TEMPLATE_VOLID" ]]; then
    msg_warn "Template ${tpl} nicht in '${TEMPLATE_STORAGE}' gefunden – versuche erneuten Download"
    pveam download "$TEMPLATE_STORAGE" "$tpl" >/dev/null 2>&1 || true
    TEMPLATE_VOLID=$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
      {
        line = $0
        sub(/^.*\//, "", line)
        sub(/[[:space:]].*$/, "", line)
        if (line == b) { print $1; exit }
      }') || true
  fi
  [[ -n "$TEMPLATE_VOLID" ]] || {
    msg_err "Template ${tpl} wurde nicht in '${TEMPLATE_STORAGE}' gefunden (pveam list ${TEMPLATE_STORAGE})."
    exit 1
  }
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ────────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local repo_clean="${REPO_URL#https://}"
  repo_clean="${repo_clean#http://}"
  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged 1
    --features "nesting=1,keyctl=1"
    --onboot 1
    --description "${APP_SLUG} - ${repo_clean}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Rootfs, ${STORAGE}"
  pct create "${args[@]}"
  if [[ -n "$DATA_PATH" ]]; then
    msg_info "Hänge Datenverzeichnis ${DATA_PATH} als ${DATA_DIR} ein"
    pct set "$CTID" --mp0 "${DATA_PATH},mp=${DATA_DIR},backup=0"
  else
    msg_info "Erstelle Datenvolumen: ${DATA_SIZE} GB auf ${DATA_STORAGE} (${DATA_DIR})"
    pct set "$CTID" --mp0 "${DATA_STORAGE}:${DATA_SIZE},mp=${DATA_DIR}"
  fi
  pct start "$CTID"
  # PVE 9 setzt onboot nicht zuverlässig aus --onboot → explizit setzen und prüfen.
  pct set "$CTID" --onboot 1 >/dev/null
  local cfg
  cfg=$(pct config "$CTID" 2>/dev/null || true)
  [[ "$cfg" == *"onboot: 1"* ]] || msg_warn "onboot: 1 konnte nicht verifiziert werden."
  msg_ok "Container ${CTID} erstellt und gestartet"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for ((i = 1; i <= 90; i++)); do
    container_running && break
    sleep 1
  done
  container_running || {
    msg_err "Container ${CTID} läuft nach 90 s nicht."
    exit 1
  }

  for ((i = 1; i <= 120; i++)); do
    CT_IP=$(pct exec "$CTID" -- ip -4 -o addr show dev eth0 2>/dev/null \
      | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  [[ -n "$CT_IP" ]] || {
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  }
  msg_ok "Container-IP: ${CT_IP}"

  # DNS im Container abwarten (apt/pip/git brauchen Namensauflösung)
  for ((i = 1; i <= 30; i++)); do
    if pct exec "$CTID" -- bash -c 'getent hosts deb.debian.org >/dev/null 2>&1' 2>/dev/null; then
      return 0
    fi
    sleep 2
  done
  msg_warn "DNS-Auflösung im Container noch nicht bestätigt – versuche Installation trotzdem."
}

# ── App-Installation im Container ────────────────────────────────────────────
render_inner_script() {
  sed \
    -e "s|@REPO_URL@|${REPO_URL}|g" \
    -e "s|@REPO_BRANCH@|${REPO_BRANCH}|g" \
    -e "s|@APP_DIR@|${INSTALL_DIR}|g" \
    -e "s|@DATA_DIR@|${DATA_DIR}|g" \
    -e "s|@APP_SLUG@|${APP_SLUG}|g" \
    -e "s|@SERVICE_NAME@|${SERVICE_NAME}|g" \
    -e "s|@APP_NAME@|${APP_NAME}|g" <<'INNER'
#!/usr/bin/env bash
# Wird im Container als root ausgeführt (von habackup.sh erzeugt, idempotent).
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

cleanup_inner() { rm -f /root/habackup-setup.env 2>/dev/null || true; }
trap cleanup_inner EXIT
trap 'echo "[setup] FEHLER: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR

if [[ -f /root/habackup-setup.env ]]; then
  set -a
  # shellcheck disable=SC1091
  . /root/habackup-setup.env
  set +a
fi

APP_DIR="@APP_DIR@"
APP_SLUG="@APP_SLUG@"
APP_NAME="@APP_NAME@"
SERVICE_NAME="@SERVICE_NAME@"
SERVICE_USER="habackup"
HELPER_SERVICE="habackup-ctl"
REPO_URL="@REPO_URL@"
REPO_BRANCH="@REPO_BRANCH@"
DATA_DIR="@DATA_DIR@"
ENV_FILE="$APP_DIR/.env.runtime"
CREDS_FILE="/root/ha-backup-credentials.txt"

PORT="${HB_PORT:?HB_PORT fehlt}"
SHARE_NAME="${HB_SHARE_NAME:?HB_SHARE_NAME fehlt}"
SMB_USER="${HB_SMB_USER:?HB_SMB_USER fehlt}"
ALLOW="${HB_ALLOW:?HB_ALLOW fehlt}"
AUTH_USER="${HB_AUTH_USER:?HB_AUTH_USER fehlt}"
FRESH="${HB_FRESH:-0}"
NEW_SMB_PASSWORD="${HB_SMB_PASSWORD:-}"
NEW_AUTH_PASSWORD="${HB_AUTH_PASSWORD:-}"
CT_IP="${HB_CT_IP:-}"

log() { echo "[setup] $*"; }
apt_get() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if apt-get -o Acquire::Retries=3 -o DPkg::Lock::Timeout=90 "$@"; then
      return 0
    fi
    echo "[setup] apt-Versuch ${attempt} fehlgeschlagen (evtl. Lock) – warte 10 s" >&2
    sleep 10
  done
  return 1
}

log "Pakete installieren (Samba, Python-venv, Git, curl)"
apt_get update -qq
apt_get install -y -qq --no-install-recommends \
  ca-certificates curl git python3 python3-venv python3-pip tzdata \
  samba samba-common-bin smbclient
apt-get check >/dev/null
for bin in smbd smbpasswd testparm smbclient; do
  command -v "$bin" >/dev/null 2>&1 || { echo "[setup] ${bin} fehlt nach apt-Installation" >&2; exit 1; }
done
python3 -c 'import venv' 2>/dev/null || { echo "[setup] python3-venv fehlt" >&2; exit 1; }

log "Zeitzone setzen (Europe/Berlin)"
timedatectl set-timezone Europe/Berlin 2>/dev/null || ln -sf /usr/share/zoneinfo/Europe/Berlin /etc/localtime || true

log "Dienstbenutzer und Datenverzeichnis einrichten"
# Fester Dienstbenutzer (systemd-Unit, Dateirechte, Samba-force-user). Der
# SMB-Login-Benutzer kann davon abweichen und wird nur für Samba angelegt.
if ! getent group "$SERVICE_USER" >/dev/null 2>&1; then
  groupadd --system "$SERVICE_USER"
fi
if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
  useradd --system --gid "$SERVICE_USER" --home-dir "$DATA_DIR" --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
fi
if [[ "$SMB_USER" != "$SERVICE_USER" ]]; then
  if ! getent group "$SMB_USER" >/dev/null 2>&1; then
    groupadd --system "$SMB_USER"
  fi
  if ! id -u "$SMB_USER" >/dev/null 2>&1; then
    useradd --system --gid "$SMB_USER" --home-dir "$DATA_DIR" --no-create-home --shell /usr/sbin/nologin "$SMB_USER"
  fi
fi
mkdir -p "$DATA_DIR"
# Bei neu formatierten Proxmox-Volumes liegt ein lost+found (Host-root → im
# unprivilegierten Container nobody) im Mountpunkt; rekursives chown bricht
# daran ab. Daher den Mountpunkt selbst chownen und alle übrigen Einträge
# einzeln – lost+found ausgenommen (wird im Samba-Share zusätzlich versteckt).
if ! chown "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR"; then
  echo "[setup] Datenverzeichnis ${DATA_DIR} nicht beschreibbar – bei Bind-Mount Besitzrechte/UID-Mapping prüfen." >&2
  exit 1
fi
if ! find "$DATA_DIR" -mindepth 1 -maxdepth 1 ! -name 'lost+found' -exec chown -R "$SERVICE_USER:$SERVICE_USER" {} +; then
  echo "[setup] Inhalte von ${DATA_DIR} nicht übertragbar – bei Bind-Mount Besitzrechte/UID-Mapping prüfen." >&2
  exit 1
fi
chmod 750 "$DATA_DIR"

log "Code holen/aktualisieren: ${REPO_URL} (${REPO_BRANCH})"
if [[ -d "$APP_DIR/.git" ]]; then
  git config --global --add safe.directory "$APP_DIR" >/dev/null 2>&1 || true
  git -C "$APP_DIR" remote set-url origin "$REPO_URL"
  git -C "$APP_DIR" fetch --prune origin "$REPO_BRANCH"
  git -C "$APP_DIR" checkout -q "$REPO_BRANCH" 2>/dev/null || git -C "$APP_DIR" checkout -q -B "$REPO_BRANCH" "origin/${REPO_BRANCH}"
  git -C "$APP_DIR" reset --hard "origin/${REPO_BRANCH}"
else
  if [[ -d "$APP_DIR" && -n "$(ls -A "$APP_DIR" 2>/dev/null || true)" ]]; then
    rm -rf "$APP_DIR"
  fi
  mkdir -p "$APP_DIR"
  git clone --branch "$REPO_BRANCH" "$REPO_URL" "$APP_DIR"
fi
for required in \
  "$APP_DIR/app/backend/habackup/main.py" \
  "$APP_DIR/app/backend/requirements.txt" \
  "$APP_DIR/app/frontend/dist/index.html" \
  "$APP_DIR/deploy/habackup-web.service" \
  "$APP_DIR/deploy/habackup-ctl.py" \
  "$APP_DIR/deploy/habackup-ctl.service" \
  "$APP_DIR/deploy/smb.conf.template"; do
  [[ -f "$required" ]] || { echo "[setup] Datei fehlt im Repo: $required" >&2; exit 1; }
done

log "Python-venv einrichten"
if [[ ! -x "$APP_DIR/.venv/bin/python" ]]; then
  python3 -m venv "$APP_DIR/.venv"
fi
"$APP_DIR/.venv/bin/pip" install --quiet --disable-pip-version-check --retries 3 -r "$APP_DIR/app/backend/requirements.txt"
"$APP_DIR/.venv/bin/python" -c 'import fastapi, uvicorn' 2>/dev/null || {
  echo "[setup] Python-Abhängigkeiten fehlen nach pip install" >&2; exit 1;
}

# Vorherige Zugangsdaten/Hash/Schwellen lesen (Update: leere neue Werte = behalten).
OLD_HASH=""
OLD_WARN=""
OLD_ERROR=""
if [[ -f "$ENV_FILE" ]]; then
  OLD_HASH=$(grep -E '^HB_AUTH_PASSWORD_HASH=' "$ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)
  OLD_WARN=$(grep -E '^HB_WARN_HOURS=' "$ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)
  OLD_ERROR=$(grep -E '^HB_ERROR_HOURS=' "$ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)
fi
if ! [[ "$OLD_WARN" =~ ^[0-9]+([.][0-9]+)?$ ]]; then OLD_WARN="36"; fi
if ! [[ "$OLD_ERROR" =~ ^[0-9]+([.][0-9]+)?$ ]]; then OLD_ERROR="168"; fi
OLD_SMB_PASSWORD=""
OLD_AUTH_PASSWORD=""
if [[ -f "$CREDS_FILE" ]]; then
  OLD_SMB_PASSWORD=$(grep -E '^SMB_PASSWORD=' "$CREDS_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)
  OLD_AUTH_PASSWORD=$(grep -E '^DASHBOARD_PASSWORD=' "$CREDS_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)
fi
FINAL_SMB_PASSWORD="${NEW_SMB_PASSWORD:-$OLD_SMB_PASSWORD}"
FINAL_AUTH_PASSWORD="${NEW_AUTH_PASSWORD:-$OLD_AUTH_PASSWORD}"
if [[ -z "$FINAL_SMB_PASSWORD" ]]; then
  echo "[setup] Kein SMB-Passwort vorhanden – bitte --smb-password angeben." >&2
  exit 1
fi
if [[ -z "$FINAL_AUTH_PASSWORD" ]]; then
  echo "[setup] Kein Dashboard-Passwort vorhanden – bitte --auth-password angeben." >&2
  exit 1
fi
FINAL_HASH="$OLD_HASH"
if [[ -n "$NEW_AUTH_PASSWORD" || -z "$FINAL_HASH" ]]; then
  FINAL_HASH=$(printf '%s' "$FINAL_AUTH_PASSWORD" | python3 -c 'import hashlib, secrets, sys; pw = sys.stdin.buffer.read(); salt = secrets.token_bytes(16); it = 260000; d = hashlib.pbkdf2_hmac("sha256", pw, salt, it); print("pbkdf2_sha256$%d$%s$%s" % (it, salt.hex(), d.hex()))')
fi

log "Samba konfigurieren (Freigabe ${SHARE_NAME}, Benutzer ${SMB_USER}, erlaubt: ${ALLOW})"
TMP_CONF=$(mktemp /etc/samba/smb.conf.XXXXXX)
sed \
  -e "s|__HB_ALLOW__|${ALLOW}|g" \
  -e "s|__HB_SHARE__|${SHARE_NAME}|g" \
  -e "s|__HB_SMB_USER__|${SMB_USER}|g" \
  -e "s|__HB_SERVICE_USER__|${SERVICE_USER}|g" \
  -e "s|__HB_DATA_DIR__|${DATA_DIR}|g" \
  "$APP_DIR/deploy/smb.conf.template" > "$TMP_CONF"
if ! testparm -s "$TMP_CONF" >/dev/null 2>&1; then
  echo "[setup] Samba-Konfiguration ist ungültig:" >&2
  testparm -s "$TMP_CONF" >&2 || true
  rm -f "$TMP_CONF"
  exit 1
fi
install -m 0644 -o root -g root "$TMP_CONF" /etc/samba/smb.conf
rm -f "$TMP_CONF"

if [[ -n "$NEW_SMB_PASSWORD" || "$FRESH" == "1" ]]; then
  log "SMB-Passwort setzen"
  printf '%s\n%s\n' "$FINAL_SMB_PASSWORD" "$FINAL_SMB_PASSWORD" | smbpasswd -a -s "$SMB_USER" >/dev/null
fi

systemctl disable --now nmbd >/dev/null 2>&1 || true
systemctl enable smbd >/dev/null 2>&1 || systemctl enable smbd
systemctl restart smbd
for _ in $(seq 1 30); do
  if systemctl is-active --quiet smbd; then break; fi
  sleep 1
done
if ! systemctl is-active --quiet smbd; then
  echo "[setup] smbd läuft nicht" >&2
  systemctl status smbd --no-pager -l >&2 || true
  exit 1
fi

log "SMB-Selbsttest (schreiben, lesen, löschen)"
TMP_SRC=$(mktemp /tmp/habackup-selftest.XXXXXX)
AUTHFILE=$(mktemp /tmp/habackup-smb.XXXXXX)
SMB_ERR=$(mktemp /tmp/habackup-smberr.XXXXXX)
chmod 600 "$AUTHFILE"
printf 'selftest-%s\n' "$(date +%s)" > "$TMP_SRC"
printf 'username = %s\npassword = %s\ndomain = WORKGROUP\n' "$SMB_USER" "$FINAL_SMB_PASSWORD" > "$AUTHFILE"
SMB_TEST_OK=""
for _ in $(seq 1 8); do
  if smbclient "//127.0.0.1/${SHARE_NAME}" -A "$AUTHFILE" -c "put ${TMP_SRC} .habackup-selftest; ls .habackup-selftest; rm .habackup-selftest" >/dev/null 2>"$SMB_ERR"; then
    SMB_TEST_OK=1
    break
  fi
  sleep 1
done
if [[ -z "$SMB_TEST_OK" ]]; then
  echo "[setup] SMB-Selbsttest fehlgeschlagen (Freigabe ${SHARE_NAME}, Benutzer ${SMB_USER}): $(cat "$SMB_ERR" 2>/dev/null | tail -n 3 | tr '\n' ' ')" >&2
  smbclient "//127.0.0.1/${SHARE_NAME}" -A "$AUTHFILE" -c 'ls' >&2 || true
  rm -f "$TMP_SRC" "$AUTHFILE" "$SMB_ERR"
  exit 1
fi
rm -f "$TMP_SRC" "$AUTHFILE" "$SMB_ERR"

log "Laufzeitkonfiguration schreiben (${ENV_FILE})"
TMP_ENV=$(mktemp "$APP_DIR/.env.runtime.XXXXXX")
cat > "$TMP_ENV" <<ENVEOF
# HA Backup Server – Laufzeitkonfiguration (von habackup.sh erzeugt)
HB_PORT=${PORT}
HB_DATA_DIR=${DATA_DIR}
HB_SHARE_NAME=${SHARE_NAME}
HB_SMB_USER=${SMB_USER}
HB_ALLOW=${ALLOW}
HB_AUTH_USER=${AUTH_USER}
HB_AUTH_PASSWORD_HASH=${FINAL_HASH}
HB_FRONTEND_DIST=${APP_DIR}/app/frontend/dist
HB_WARN_HOURS=${OLD_WARN}
HB_ERROR_HOURS=${OLD_ERROR}
LANG=C.UTF-8
LC_ALL=C.UTF-8
PYTHONDONTWRITEBYTECODE=1
PYTHONUNBUFFERED=1
ENVEOF

log "Dateirechte setzen"
chown -R root:"$SERVICE_USER" "$APP_DIR"
chmod -R g+rX,o-rwx "$APP_DIR"
chmod 700 "$APP_DIR/.git" 2>/dev/null || true
chown root:"$SERVICE_USER" "$TMP_ENV"
chmod 640 "$TMP_ENV"
mv "$TMP_ENV" "$ENV_FILE"

APP_VER=$(cd "$APP_DIR/app/backend" && "$APP_DIR/.venv/bin/python" -c 'import habackup; print(habackup.VERSION)' 2>/dev/null || echo "1.0.0")
echo "$APP_VER" > "$APP_DIR/.version"
chmod 644 "$APP_DIR/.version"

log "systemd-Units und Einstellungsdienst installieren"
install -m 0644 "$APP_DIR/deploy/habackup-web.service" "/etc/systemd/system/${SERVICE_NAME}.service"
install -m 0644 "$APP_DIR/deploy/habackup-ctl.service" "/etc/systemd/system/${HELPER_SERVICE}.service"
install -m 0755 -o root -g root "$APP_DIR/deploy/habackup-ctl.py" /usr/local/sbin/habackup-ctl
systemctl daemon-reload
systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || systemctl enable "$SERVICE_NAME"
systemctl enable "$HELPER_SERVICE" >/dev/null 2>&1 || systemctl enable "$HELPER_SERVICE"
systemctl restart "$HELPER_SERVICE"
HELPER_SOCKET_OK=""
for _ in $(seq 1 40); do
  if [[ -S /run/habackup/ctl.sock ]]; then HELPER_SOCKET_OK=1; break; fi
  sleep 0.5
done
if [[ -z "$HELPER_SOCKET_OK" ]]; then
  echo "[setup] Einstellungsdienst ${HELPER_SERVICE} ist nicht bereit (Socket /run/habackup/ctl.sock fehlt)" >&2
  systemctl status "$HELPER_SERVICE" --no-pager -l >&2 || true
  exit 1
fi
systemctl restart "$SERVICE_NAME"

log "Healthcheck (Port ${PORT})"
HEALTH_OK=""
for _ in $(seq 1 120); do
  BODY=$(curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/health" 2>/dev/null || true)
  if [[ "$BODY" == *'"app":"habackup"'* && "$BODY" == *'"status":"ok"'* ]]; then
    HEALTH_OK=1
    break
  fi
  sleep 1
done
if [[ -z "$HEALTH_OK" ]]; then
  echo "[setup] Healthcheck fehlgeschlagen – Diagnose:" >&2
  systemctl status "$SERVICE_NAME" --no-pager -l >&2 || true
  journalctl -u "$SERVICE_NAME" -n 80 --no-pager >&2 || true
  exit 1
fi

TMP_CREDS=$(mktemp /root/ha-backup-credentials.XXXXXX)
cat > "$TMP_CREDS" <<CREDS
# HA Backup Server – Zugangsdaten (nur root; nach dem Notieren löschen)
DASHBOARD_URL=http://${CT_IP}:${PORT}/
DASHBOARD_USER=${AUTH_USER}
DASHBOARD_PASSWORD=${FINAL_AUTH_PASSWORD}
SMB_SERVER=${CT_IP}
SMB_SHARE=${SHARE_NAME}
SMB_USER=${SMB_USER}
SMB_PASSWORD=${FINAL_SMB_PASSWORD}
CREDS
chmod 600 "$TMP_CREDS"
mv "$TMP_CREDS" "$CREDS_FILE"

log "Fertig – ${APP_NAME} (${APP_SLUG}) läuft auf Port ${PORT}"
INNER
}

install_app() {
  local mode=$1
  CURRENT_STAGE="App-Installation"
  INNER_FILE=$(mktemp /tmp/habackup-inner.XXXXXX.sh)
  render_inner_script > "$INNER_FILE"
  chmod 600 "$INNER_FILE"

  msg_info "Übertrage Installationsskript in den Container"
  pct exec "$CTID" -- tee /root/habackup-setup.sh >/dev/null < "$INNER_FILE"
  pct exec "$CTID" -- chmod 700 /root/habackup-setup.sh

  ENV_FILE_TMP=$(mktemp /tmp/habackup-env.XXXXXX)
  chmod 600 "$ENV_FILE_TMP"
  {
    printf 'HB_PORT=%q\n' "$APP_PORT"
    printf 'HB_SHARE_NAME=%q\n' "$SHARE_NAME"
    printf 'HB_SMB_USER=%q\n' "$SMB_USER"
    printf 'HB_ALLOW=%q\n' "$ALLOW_LIST"
    printf 'HB_AUTH_USER=%q\n' "$AUTH_USER"
    printf 'HB_SMB_PASSWORD=%q\n' "$SMB_PASSWORD"
    printf 'HB_AUTH_PASSWORD=%q\n' "$AUTH_PASSWORD"
    printf 'HB_CT_IP=%q\n' "$CT_IP"
    if [[ "$mode" == "fresh" ]]; then
      printf 'HB_FRESH=1\n'
    else
      printf 'HB_FRESH=0\n'
    fi
  } > "$ENV_FILE_TMP"
  msg_info "Übertrage Konfiguration in den Container"
  pct exec "$CTID" -- tee /root/habackup-setup.env >/dev/null < "$ENV_FILE_TMP"
  rm -f "$ENV_FILE_TMP"
  ENV_FILE_TMP=""
  pct exec "$CTID" -- chmod 600 /root/habackup-setup.env

  msg_info "Installiere ${APP_NAME} im Container (Pakete, Samba, venv, Service) – das dauert einige Minuten …"
  pct exec "$CTID" -- bash /root/habackup-setup.sh
  msg_ok "App-Installation abgeschlossen"
}

# ── Verifikation ─────────────────────────────────────────────────────────────
verify() {
  CURRENT_STAGE="Verifikation"
  local ok=1 i active=0 smb_active=0 http_ok=0 mount_ok=0 body url
  local root_code manifest_code sw_code api_code auth_code dash_user dash_pass auth_body
  url="http://${CT_IP}:${APP_PORT}${HEALTH_PATH}"

  for ((i = 1; i <= 60; i++)); do
    if pct exec "$CTID" -- mountpoint -q "$DATA_DIR" 2>/dev/null; then mount_ok=1; break; fi
    sleep 1
  done
  if ((mount_ok)); then
    msg_ok "Daten-Mount ${DATA_DIR} ist eingebunden"
  else
    msg_err "Daten-Mount ${DATA_DIR} fehlt im Container"
    ok=0
  fi

  for ((i = 1; i <= 45; i++)); do
    active=0; smb_active=0
    if pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then active=1; fi
    if pct exec "$CTID" -- systemctl is-active --quiet "$SMB_SERVICE" 2>/dev/null; then smb_active=1; fi
    if ((active == 1 && smb_active == 1)); then break; fi
    sleep 2
  done
  if ((active)); then
    msg_ok "Service ${SERVICE_NAME} ist aktiv"
  else
    msg_err "Service ${SERVICE_NAME} ist NICHT aktiv"
    ok=0
  fi
  if ((smb_active)); then
    msg_ok "Samba (${SMB_SERVICE}) ist aktiv"
  else
    msg_err "Samba (${SMB_SERVICE}) ist NICHT aktiv"
    ok=0
  fi
  if pct exec "$CTID" -- systemctl is-active --quiet habackup-ctl 2>/dev/null && pct exec "$CTID" -- bash -c 'test -S /run/habackup/ctl.sock' 2>/dev/null; then
    msg_ok "Einstellungsdienst habackup-ctl ist aktiv (Unix-Socket bereit)"
  else
    msg_err "Einstellungsdienst habackup-ctl ist NICHT aktiv oder Socket fehlt"
    ok=0
  fi

  for ((i = 1; i <= 60; i++)); do
    body=$(curl -fsSL --max-time 10 "$url" 2>/dev/null || true)
    if [[ "$body" == *'"app":"habackup"'* && "$body" == *'"status":"ok"'* ]]; then
      http_ok=1
      break
    fi
    sleep 2
  done
  if ((http_ok)); then
    msg_ok "Healthcheck: ${url} = 200 (status ok)"
  else
    msg_err "${APP_NAME} antwortet nach 120 s nicht auf Port ${APP_PORT}"
    ok=0
  fi

  root_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/" 2>/dev/null || true)
  manifest_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/manifest.webmanifest" 2>/dev/null || true)
  sw_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/sw.js" 2>/dev/null || true)
  if [[ "$root_code" =~ ^(200|301|302|307)$ && "$manifest_code" == "200" && "$sw_code" == "200" ]]; then
    msg_ok "Web-UI, Manifest und Service Worker erreichbar"
  else
    msg_err "UI-Assets nicht erreichbar (index=${root_code:-?}, manifest=${manifest_code:-?}, sw=${sw_code:-?})"
    ok=0
  fi

  api_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/api/status" 2>/dev/null || true)
  dash_user=$(read_ct_creds DASHBOARD_USER | tr -d '[:space:]' || true)
  dash_pass=$(read_ct_creds DASHBOARD_PASSWORD | tr -d '[:space:]' || true)
  auth_code="000"
  auth_body=""
  if [[ -n "$dash_user" && -n "$dash_pass" ]]; then
    auth_body=$(curl -fsSL --max-time 10 -u "${dash_user}:${dash_pass}" "http://${CT_IP}:${APP_PORT}/api/status" 2>/dev/null || true)
    auth_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 -u "${dash_user}:${dash_pass}" "http://${CT_IP}:${APP_PORT}/api/status" 2>/dev/null || true)
  fi
  if [[ "$api_code" == "401" ]]; then
    msg_ok "API ohne Anmeldung gesperrt (HTTP 401)"
  else
    msg_err "API ohne Anmeldung erwartet 401, erhalten: ${api_code:-?}"
    ok=0
  fi
  if [[ "$auth_code" == "200" && "$auth_body" == *'"app":"habackup"'* && "$auth_body" == *'"backups"'* ]]; then
    msg_ok "API mit Anmeldung erreichbar (HTTP 200)"
  else
    msg_err "API mit Anmeldung fehlgeschlagen (HTTP ${auth_code:-?})"
    ok=0
  fi

  if ((!ok)); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 | tail -n 30 || true
    pct exec "$CTID" -- systemctl status "$SMB_SERVICE" --no-pager -l 2>&1 | tail -n 20 || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager 2>&1 | tail -n 100 || true
    pct exec "$CTID" -- ss -ltnp 2>/dev/null || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

summary() {
  local mode=${1:-fresh}
  local app_ver cfg rootfs mp0
  local dash_user dash_pw smb_server smb_share smb_user smb_pw
  app_ver=$(pct exec "$CTID" -- cat "$INSTALL_DIR/.version" 2>/dev/null | tr -d '[:space:]' || true)
  cfg=$(pct config "$CTID" 2>/dev/null || true)
  rootfs=$(printf '%s\n' "$cfg" | awk -F': ' '/^rootfs:/ {print $2; exit}')
  mp0=$(printf '%s\n' "$cfg" | awk -F': ' '/^mp0:/ {print $2; exit}')

  # Immer die aktuell gültigen Zugangsdaten aus dem Container ausgeben – auch
  # nach UI-Änderungen oder bei einem Update. Passwörter werden nie gekürzt.
  dash_user=$(read_ct_creds DASHBOARD_USER | tr -d '\r' || true)
  dash_pw=$(read_ct_creds DASHBOARD_PASSWORD | tr -d '\r' || true)
  smb_server=$(read_ct_creds SMB_SERVER | tr -d '[:space:]\r' || true)
  smb_share=$(read_ct_creds SMB_SHARE | tr -d '[:space:]\r' || true)
  smb_user=$(read_ct_creds SMB_USER | tr -d '[:space:]\r' || true)
  smb_pw=$(read_ct_creds SMB_PASSWORD | tr -d '\r' || true)
  dash_user=${dash_user:-$AUTH_USER}
  smb_server=${smb_server:-$CT_IP}
  smb_share=${smb_share:-$SHARE_NAME}
  smb_user=${smb_user:-$SMB_USER}
  if [[ -z "$dash_pw" ]]; then dash_pw="${AUTH_PASSWORD:-<nicht gesetzt>}"; fi
  if [[ -z "$smb_pw" ]]; then smb_pw="${SMB_PASSWORD:-<nicht gesetzt>}"; fi

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '\n'
  printf '  Hostname  : %s\n' "$APP_SLUG"
  printf '  CTID      : %s\n' "$CTID"
  printf '  Version   : %s (Installer v%s)\n' "${app_ver:-$INSTALLER_VERSION}" "$INSTALLER_VERSION"
  printf '  Rootfs    : %s\n' "${rootfs:-${DISK} GB auf ${STORAGE}}"
  printf '  Daten     : %s\n' "${mp0:-${DATA_SIZE} GB auf ${DATA_STORAGE}}"
  printf '\n'
  printf '  Nächster Schritt in Home Assistant:\n'
  printf '    Einstellungen → System → Speicher → Speicher hinzufügen\n'
  printf '    Typ Samba/Windows (CIFS), Nutzung Backup, Server %s, Freigabe %s,\n' "$smb_server" "$smb_share"
  printf '    Benutzer %s, Passwort: siehe ZUGANGSDATEN unten.\n' "$smb_user"
  printf '    Danach unter Backups → Backup-Einstellungen → Orte aktivieren.\n'
  printf '\n'
  printf '  Update    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update\n' "$CTID" "${RAW_URL}"
  printf '  Status    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status\n' "$CTID" "${RAW_URL}"
  printf '  Entfernen : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --yes\n' "$CTID" "${RAW_URL}"
  printf '  Konsole   : pct enter %s\n' "$CTID"
  printf '\n'
  # Der Zugangsdaten-Block ist bewusst die letzte Ausgabe, damit Benutzer und
  # Passwörter direkt nach dem Lauf sichtbar sind und man sich sofort anmelden kann.
  printf '%s════════════════════════════════════════════════════════════════%s\n' "$GN" "$CL"
  printf '  JETZT ANMELDEN – ZUGANGSDATEN\n'
  printf '%s════════════════════════════════════════════════════════════════%s\n' "$GN" "$CL"
  printf '  Dashboard-URL       : http://%s:%s/\n' "$smb_server" "$APP_PORT"
  printf '  Dashboard-Benutzer  : %s\n' "$dash_user"
  printf '  Dashboard-Passwort  : %s\n' "$dash_pw"
  printf '  ────────────────────────────────────────────────────────────────\n'
  printf '  SMB-Server          : %s\n' "$smb_server"
  printf '  SMB-Freigabe        : %s\n' "$smb_share"
  printf '  SMB-Pfad            : \\\\%s\\%s\n' "$smb_server" "$smb_share"
  printf '  SMB-Benutzer        : %s\n' "$smb_user"
  printf '  SMB-Passwort        : %s\n' "$smb_pw"
  if [[ "$mode" == "fresh" && -n "$CT_PASSWORD" ]]; then
    printf '  ────────────────────────────────────────────────────────────────\n'
    printf '  Root-Benutzer (CT)  : root\n'
    printf '  Root-Passwort (CT)  : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '%s════════════════════════════════════════════════════════════════%s\n' "$GN" "$CL"
  printf '  Alles änderbar im Dashboard unter „Einstellungen“ (Samba-Freigabe,\n'
  printf '  SMB-Login, Dashboard-Zugang, Port, Ampel) – ohne SSH.\n'
  printf '  Diese Daten liegen auch im Container: /root/ha-backup-credentials.txt\n'
}

# ── Update ───────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  pct status "$CTID" &>/dev/null || {
    msg_err "Container ${CTID} existiert nicht."
    exit 1
  }
  if ! container_running; then
    msg_info "Starte Container ${CTID} …"
    pct start "$CTID" >/dev/null 2>&1 || true
  fi
  wait_for_container

  local stored_port stored_share stored_smb_user stored_auth_user stored_allow
  stored_port=$(read_ct_env HB_PORT | tr -d '[:space:]' || true)
  stored_share=$(read_ct_env HB_SHARE_NAME | tr -d '[:space:]' || true)
  stored_smb_user=$(read_ct_env HB_SMB_USER | tr -d '[:space:]' || true)
  stored_auth_user=$(read_ct_env HB_AUTH_USER | tr -d '[:space:]' || true)
  stored_allow=$(read_ct_env HB_ALLOW || true)

  if ((PORT_EXPLICIT == 0)) && [[ "$stored_port" =~ ^[0-9]+$ ]]; then APP_PORT="$stored_port"; fi
  if ((SHARE_EXPLICIT == 0)) && [[ -n "$stored_share" ]]; then SHARE_NAME="$stored_share"; fi
  if ((SMB_USER_EXPLICIT == 0)) && [[ -n "$stored_smb_user" ]]; then SMB_USER="$stored_smb_user"; fi
  if ((AUTH_USER_EXPLICIT == 0)) && [[ -n "$stored_auth_user" ]]; then AUTH_USER="$stored_auth_user"; fi
  if ((HA_IP_EXPLICIT == 0)) && [[ -n "$stored_allow" ]]; then
    ALLOW_LIST="$stored_allow"
  else
    ALLOW_LIST=$(build_allow_list)
  fi

  if [[ -n "$stored_smb_user" && "$SMB_USER" != "$stored_smb_user" && -z "$SMB_PASSWORD" ]]; then
    msg_err "SMB-Benutzer ändern: bitte zusätzlich --smb-password angeben (sonst fehlt das Passwort für den neuen Benutzer)."
    exit 1
  fi
  validate_options

  local conf_before creds_before conf_after creds_after
  conf_before=$(pct exec "$CTID" -- bash -c 'sha256sum /etc/samba/smb.conf 2>/dev/null | cut -d" " -f1' 2>/dev/null | tr -d '[:space:]' || true)
  creds_before=$(pct exec "$CTID" -- bash -c 'sha256sum /root/ha-backup-credentials.txt 2>/dev/null | cut -d" " -f1' 2>/dev/null | tr -d '[:space:]' || true)

  msg_info "Aktualisiere ${APP_NAME} aus ${REPO_URL} (${REPO_BRANCH}) – Daten und Passwörter bleiben erhalten"
  install_app update
  verify

  conf_after=$(pct exec "$CTID" -- bash -c 'sha256sum /etc/samba/smb.conf 2>/dev/null | cut -d" " -f1' 2>/dev/null | tr -d '[:space:]' || true)
  creds_after=$(pct exec "$CTID" -- bash -c 'sha256sum /root/ha-backup-credentials.txt 2>/dev/null | cut -d" " -f1' 2>/dev/null | tr -d '[:space:]' || true)
  if [[ -n "$conf_before" && "$conf_before" == "$conf_after" && -n "$creds_before" && "$creds_before" == "$creds_after" ]]; then
    msg_ok "Samba-Konfiguration und Zugangsdaten unverändert (SHA-256 ${conf_before:0:12}…) – Daten erhalten"
  else
    msg_info "Konfiguration aktualisiert (smb.conf ${conf_before:0:12}… → ${conf_after:0:12}…, Credentials ${creds_before:0:12}… → ${creds_after:0:12}…)"
  fi
  msg_ok "Update abgeschlossen (Daten in ${DATA_DIR} erhalten)."
}

# ── Status / Uninstall ───────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  resolve_existing_ctid
  local stored_port
  stored_port=$(read_ct_env HB_PORT | tr -d '[:space:]' || true)
  if ((PORT_EXPLICIT == 0)) && [[ "$stored_port" =~ ^[0-9]+$ ]]; then APP_PORT="$stored_port"; fi

  local state="stopped" ip="" web="inactive" smb="inactive" helper="inactive" http_code="000" ver="-" share="" smb_user=""
  container_running && state="running"
  if [[ "$state" == "running" ]]; then
    if pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then web="active"; fi
    if pct exec "$CTID" -- systemctl is-active --quiet "$SMB_SERVICE" 2>/dev/null; then smb="active"; fi
    if pct exec "$CTID" -- systemctl is-active --quiet habackup-ctl 2>/dev/null; then helper="active"; fi
    ip=$(pct exec "$CTID" -- hostname -I 2>/dev/null | tr ' ' '\n' | sed -n '1p') || true
    ver=$(pct exec "$CTID" -- cat "$INSTALL_DIR/.version" 2>/dev/null | tr -d '[:space:]' || true)
    share=$(read_ct_env HB_SHARE_NAME | tr -d '[:space:]' || true)
    smb_user=$(read_ct_env HB_SMB_USER | tr -d '[:space:]' || true)
    if [[ -n "$ip" ]]; then
      http_code=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 \
        "http://${ip}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
      [[ -n "$http_code" ]] || http_code="000"
    fi
  fi
  printf '  Container : %s (%s)\n' "$CTID" "$APP_SLUG"
  printf '  Zustand   : %s\n' "$state"
  printf '  Dienste   : %s=%s, %s=%s, habackup-ctl=%s\n' "$SERVICE_NAME" "$web" "$SMB_SERVICE" "$smb" "$helper"
  printf '  Version   : %s (Installer v%s)\n' "${ver:-$INSTALLER_VERSION}" "$INSTALLER_VERSION"
  printf '  IP        : %s\n' "${ip:-<keine>}"
  printf '  Dashboard : http://%s:%s/\n' "${ip:-<ip>}" "$APP_PORT"
  printf '  Health    : %s -> http://%s:%s%s\n' "$http_code" "${ip:-<ip>}" "$APP_PORT" "$HEALTH_PATH"
  if [[ -n "$share" || -n "$smb_user" ]]; then
    printf '  Freigabe  : \\\\%s\\%s (Benutzer %s)\n' "${ip:-<ip>}" "${share:-?}" "${smb_user:-?}"
  fi
  if [[ "$state" == "running" ]]; then
    local info count size newest
    info=$(pct exec "$CTID" -- bash -c 'D=/srv/ha-backup; if [ -d "$D" ]; then n=$(find "$D" -maxdepth 1 -type f ! -name ".*" | wc -l); sz=$(du -sh "$D" 2>/dev/null | cut -f1); newest=$(find "$D" -maxdepth 1 -type f ! -name ".*" -printf "%TY-%Tm-%Td %TH:%TM %f\n" 2>/dev/null | sort -r | head -n1); echo "${n}|${sz:-?}|${newest}"; fi' 2>/dev/null || true)
    if [[ -n "$info" ]]; then
      IFS='|' read -r count size newest <<< "$info"
      printf '  Backups   : %s Dateien, %s, neuestes: %s\n' "${count:-0}" "${size:-?}" "${newest:-<keins>}"
    fi
    printf '  Zugang    : /root/ha-backup-credentials.txt im Container (0600)\n'
  fi
  [[ "$state" == "running" && "$web" == "active" && "$smb" == "active" && "$helper" == "active" ]] || exit 1
}

uninstall_script() {
  CURRENT_STAGE="Uninstall"
  resolve_existing_ctid
  if ((!ASSUME_YES)); then
    if ((NON_INTERACTIVE)); then
      msg_err "Uninstall im non-interactive Modus benötigt --yes."
      exit 1
    fi
    if ! ask_yes_no "Container ${CTID} (${APP_NAME}) inkl. Daten wirklich löschen?" n; then
      msg_info "Abgebrochen."
      exit 0
    fi
  fi
  local mp0 host_path=""
  mp0=$(pct config "$CTID" 2>/dev/null | awk -F': ' '/^mp0:/ {print $2; exit}' || true)
  if [[ "$mp0" == /* ]]; then
    host_path="${mp0%%,*}"
  fi
  stop_container
  pct destroy "$CTID" --purge
  msg_ok "Container ${CTID} (${APP_NAME}) entfernt."
  if [[ -n "$host_path" ]]; then
    printf '  Hinweis: Das Bind-Mount-Verzeichnis %s auf dem Host bleibt erhalten (nicht gelöscht).\n' "$host_path"
  fi
}

# ── Hauptablauf ──────────────────────────────────────────────────────────────
build_allow_list() {
  if [[ -n "$HA_IP" ]]; then
    printf '127.0.0.1 %s' "$HA_IP"
    return 0
  fi
  local subnet=""
  if [[ "$CT_IP" =~ ^([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})\.[0-9]{1,3}$ ]]; then
    subnet="${BASH_REMATCH[1]}.0/24"
  fi
  if [[ -n "$subnet" ]]; then
    printf '127.0.0.1 %s' "$subnet"
  else
    printf '127.0.0.1'
  fi
}

main() {
  if [[ "$ACTION" == "print-inner" ]]; then
    render_inner_script
    exit 0
  fi

  setup_logging
  require_root

  case "$ACTION" in
    update)
      resolve_existing_ctid
      update_script
      summary update
      exit 0
      ;;
    status)
      status_script
      exit 0
      ;;
    uninstall)
      uninstall_script
      exit 0
      ;;
  esac

  if [[ -z "$CTID" ]]; then
    CTID=$(next_free_id)
  fi

  # Idempotenz: existierender Container an dieser ID → Update anbieten bzw. neu aufsetzen.
  if pct status "$CTID" &>/dev/null || qm status "$CTID" &>/dev/null; then
    local existing_host="" existing_is_ct=0
    if pct status "$CTID" &>/dev/null; then existing_is_ct=1; fi
    if ((existing_is_ct)); then
      existing_host=$(ct_hostname_of "$CTID" || true)
    else
      existing_host="VM"
    fi
    if ((FORCE)) && ((existing_is_ct)) && [[ "$existing_host" == "$APP_SLUG" || -z "$existing_host" ]]; then
      msg_warn "--force: vorhandenen ${APP_NAME}-Container ${CTID} neu aufsetzen"
      stop_container
      pct destroy "$CTID" --purge
    elif ((existing_is_ct)) && [[ "$existing_host" == "$APP_SLUG" || -z "$existing_host" ]]; then
      msg_warn "Container ${CTID} existiert bereits."
      if ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
        update_script
        summary update
        exit 0
      fi
      msg_info "Kein Update gewünscht – beende."
      exit 0
    else
      msg_err "ID ${CTID} ist bereits belegt (${existing_host:-unbekannt}). Andere ID wählen."
      exit 1
    fi
  fi

  validate_ctid "$CTID" || exit 1

  # Interaktive Abfragen (Defaults in Klammern).
  if ((!NON_INTERACTIVE)); then
    local input
    ask "Container-ID" "$CTID" input
    while ! validate_ctid "$input"; do
      ask "Container-ID" "$CTID" input
    done
    CTID="$input"

    ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
    if [[ -n "$STATIC_IP" ]]; then
      ask "Gateway" "$GATEWAY" GATEWAY
    fi
    if [[ -z "$DATA_PATH" ]]; then
      ask "Datenvolumen in GB" "$DATA_SIZE" DATA_SIZE
      ask "Alternativer Datenpfad auf dem Host (leer = Proxmox-Volume; z. B. /mnt/usb/ha-backup)" "$DATA_PATH" DATA_PATH
      if [[ -n "$DATA_PATH" && "$DATA_PATH" != "/" ]]; then
        DATA_PATH="${DATA_PATH%/}"
      fi
    fi
    ask "Nur diese HA-IP/CIDR für Samba erlauben (leer = ganzes Subnetz)" "$HA_IP" HA_IP
    if [[ -n "$HA_IP" ]]; then HA_IP_EXPLICIT=1; fi
    ask "Root-Passwort für den Container (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  fi

  validate_options

  # Passwörter nur bei Neuinstallation erzeugen; bei Update bedeutet leer = behalten.
  if [[ -z "$SMB_PASSWORD" ]]; then SMB_PASSWORD=$(openssl rand -hex 10); fi
  if [[ -z "$AUTH_PASSWORD" ]]; then AUTH_PASSWORD=$(openssl rand -hex 10); fi
  if [[ -z "$CT_PASSWORD" ]]; then CT_PASSWORD=$(openssl rand -base64 12); fi

  select_storages
  prepare_data_path
  select_template
  create_container
  wait_for_container
  ALLOW_LIST=$(build_allow_list)
  install_app fresh
  verify
  summary fresh
}

main "$@"
