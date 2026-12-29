#!/usr/bin/env bash
# =============================================================================
#  HA Backup Server – Mock-PVE-Harness (testet install/habackup.sh ohne Proxmox)
#  Aufruf:  bash harness/run.sh
#
#  Getestet: --help, --print-inner (Substitution, Syntax, minimaler PATH),
#  Options-Validierung, Storage-Wahl (Thin, Fallback, Bytes, voll, Daten zu
#  groß, explizit), Template-Arch, ID-Kollision mit VM, Install (Volume und
#  Bind-Mount/--data-path), Passwort-Generierung, HA-IP/Allowlist, One-Liner-
#  Formen, Idempotenz, Update (Erhalt von Konfig/Passwörtern/Daten, gestoppter
#  CT, neue Passwörter, Port, Share, Fehlerfall SMB-User), Status (läuft/
#  gestoppt/fehlt), Uninstall (Bind-Daten bleiben), Fehlerkette.
# =============================================================================
set -Eeuo pipefail

cd "$(dirname "$0")/.."
SCRIPT="install/habackup.sh"
[[ -f "$SCRIPT" ]] || { echo "Installer nicht gefunden: $SCRIPT" >&2; exit 1; }
APP_SLUG="habackup"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/HomeAssistantBackupServer/main/install/habackup.sh"

TMP=$(mktemp -d /tmp/habackup-harness.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; STATE="$TMP/state"; mkdir -p "$BIN" "$STATE"
export MOCK_STATE="$STATE"

# ── Mocks ───────────────────────────────────────────────────────────────────
cat > "$BIN/pct" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
cmd="${1:-}"; shift || true
key_of() { # <datei> <KEY>
  local file=$1 key=$2
  [[ -f "$file" ]] || return 0
  grep -E "^${key}=" "$file" 2>/dev/null | tail -n 1 | cut -d= -f2- || true
}
case "$cmd" in
  list)
    echo "VMID       Status     Lock         Name"
    for f in "$STATE"/ct-*; do
      [[ "$f" =~ /ct-[0-9]+$ ]] || continue
      id="${f##*/ct-}"
      if [[ -f "$STATE/ct-$id-stopped" ]]; then st="stopped"; else st="running"; fi
      name="habackup"
      [[ -f "$STATE/ct-$id-name" ]] && name=$(cat "$STATE/ct-$id-name")
      printf '%s %s %s\n' "$id" "$st" "$name"
    done ;;
  status)
    id="${1:-}"
    if [[ -f "$STATE/ct-$id" ]]; then
      if [[ -f "$STATE/ct-$id-stopped" ]]; then echo "status: stopped"; else echo "status: running"; fi
      exit 0
    fi
    echo "Configuration file does not exist" >&2; exit 1 ;;
  create)
    id="$1"; shift
    if [[ "${MOCK_FAIL_CREATE:-0}" == "1" ]]; then
      echo "mock: pct create fehlgeschlagen" >&2; exit 1
    fi
    printf '%s\n' "$*" > "$STATE/ct-$id-create.log"
    hostname="habackup"; rootfs_arg=""; prev=""
    for w in "$@"; do
      [[ "$prev" == "--hostname" ]] && hostname="$w"
      [[ "$prev" == "--rootfs" ]] && rootfs_arg="$w"
      prev="$w"
    done
    printf '%s' "$hostname" > "$STATE/ct-$id-name"
    if [[ "$rootfs_arg" == *:* ]]; then
      printf '%s:vm-%s-disk-0,size=%sG\n' "${rootfs_arg%%:*}" "$id" "${rootfs_arg##*:}" > "$STATE/ct-$id-rootfs"
    fi
    touch "$STATE/ct-$id"; rm -f "$STATE/ct-$id-stopped"; exit 0 ;;
  set)
    echo "set $*" >> "$STATE/set.log"
    id="${1:-}"; shift || true
    prev=""
    for w in "$@"; do
      if [[ "$prev" == "--mp0" ]]; then printf '%s' "$w" > "$STATE/ct-$id-mp0"; fi
      if [[ "$prev" == "--onboot" ]]; then printf '%s' "$w" > "$STATE/ct-$id-onboot"; fi
      prev="$w"
    done
    exit 0 ;;
  start)
    id="${1:-}"; echo "start $*" >> "$STATE/start.log"; rm -f "$STATE/ct-$id-stopped"; exit 0 ;;
  stop)
    if [[ "$*" == *"--timeout"* ]]; then echo "pct stop <vmid> [OPTIONS]" >&2; exit 255; fi
    id="${1:-}"; echo "stop $*" >> "$STATE/stop.log"; touch "$STATE/ct-$id-stopped"; exit 0 ;;
  destroy)
    echo "destroy $*" >> "$STATE/destroy.log"
    id="${1:-}"
    rm -f "$STATE/ct-$id" "$STATE/ct-$id-stopped" "$STATE/ct-$id-name" "$STATE/ct-$id-rootfs" \
          "$STATE/ct-$id-mp0" "$STATE/ct-$id-onboot" "$STATE/ct-$id-env" "$STATE/ct-$id-creds" \
          "$STATE/ct-$id-creds-hash" "$STATE/ct-$id-smbconf-hash" "$STATE/ct-$id-version"
    exit 0 ;;
  exec)
    id="${1:-}"; shift || true; [[ "${1:-}" == "--" ]] && shift
    args="$*"
    if [[ ! -f "$STATE/ct-$id" ]]; then echo "mock: CT $id existiert nicht" >&2; exit 1; fi
    if [[ "$args" == *"ip -4 -o addr"* ]]; then echo "2: eth0    inet ${MOCK_CT_IP:-10.120.1.99}/24 scope global eth0"; exit 0; fi
    if [[ "$args" == *"hostname -I"* ]]; then echo "${MOCK_CT_IP:-10.120.1.99} "; exit 0; fi
    if [[ "$args" == *"getent hosts"* ]]; then exit 0; fi
    if [[ "$args" == *"mountpoint -q"* ]]; then
      if [[ "${MOCK_NO_MOUNT:-0}" == "1" || ! -f "$STATE/ct-$id-mp0" ]]; then exit 1; fi
      exit 0
    fi
    if [[ "$args" == *"systemctl is-active"* ]]; then
      if [[ "$args" == *"habackup-web"* && "${MOCK_WEB_FAIL:-0}" == "1" ]]; then exit 3; fi
      if [[ "$args" == *"smbd"* && "${MOCK_SMB_FAIL:-0}" == "1" ]]; then exit 3; fi
      if [[ -f "$STATE/ct-$id-stopped" ]]; then exit 3; fi
      exit 0
    fi
    if [[ "$args" == *"tee /root/habackup-setup.sh"* ]]; then cat >/dev/null 2>&1 || true; exit 0; fi
    if [[ "$args" == *"tee /root/habackup-setup.env"* ]]; then cat > "$STATE/last-setup-env"; exit 0; fi
    if [[ "$args" == *"chmod 700 /root/habackup-setup.sh"* || "$args" == *"chmod 600 /root/habackup-setup.env"* ]]; then exit 0; fi
    if [[ "$args" == *"bash /root/habackup-setup.sh"* ]]; then
      if [[ "${MOCK_SETUP_FAIL:-0}" == "1" ]]; then echo "[setup] mock: absichtlicher Fehler" >&2; exit 1; fi
      # Inner-Script-Verhalten simulieren: Zugangsdaten/Env/Hashes im State ablegen.
      [[ -f "$STATE/last-setup-env" ]] || { echo "mock: setup env fehlt" >&2; exit 1; }
      # shellcheck disable=SC1090
      source "$STATE/last-setup-env"
      creds="$STATE/ct-$id-creds"; envf="$STATE/ct-$id-env"
      old_smb=""; old_auth=""; old_hash=""
      [[ -f "$creds" ]] && old_smb=$(key_of "$creds" SMB_PASSWORD)
      [[ -f "$creds" ]] && old_auth=$(key_of "$creds" DASHBOARD_PASSWORD)
      [[ -f "$envf" ]] && old_hash=$(key_of "$envf" HB_AUTH_PASSWORD_HASH)
      final_smb="${HB_SMB_PASSWORD:-$old_smb}"
      final_auth="${HB_AUTH_PASSWORD:-$old_auth}"
      if [[ -z "$final_smb" || -z "$final_auth" ]]; then echo "mock: Passwort fehlt (fresh=$HB_FRESH)" >&2; exit 1; fi
      final_hash="$old_hash"
      if [[ -n "${HB_AUTH_PASSWORD:-}" || -z "$final_hash" ]]; then
        final_hash="pbkdf2_sha256\$260000\$mock\$$(printf '%s' "$final_auth" | sha256sum | cut -d' ' -f1)"
      fi
      cat > "$envf" <<ENV
HB_PORT=${HB_PORT}
HB_SHARE_NAME=${HB_SHARE_NAME}
HB_SMB_USER=${HB_SMB_USER}
HB_ALLOW=${HB_ALLOW}
HB_AUTH_USER=${HB_AUTH_USER}
HB_AUTH_PASSWORD_HASH=${final_hash}
HB_DATA_DIR=/srv/ha-backup
ENV
      cat > "$creds" <<CREDS
DASHBOARD_URL=http://${HB_CT_IP}:${HB_PORT}/
DASHBOARD_USER=${HB_AUTH_USER}
DASHBOARD_PASSWORD=${final_auth}
SMB_SERVER=${HB_CT_IP}
SMB_SHARE=${HB_SHARE_NAME}
SMB_USER=${HB_SMB_USER}
SMB_PASSWORD=${final_smb}
CREDS
      printf '%s' "$(sha256sum "$creds" | cut -d' ' -f1)" > "$STATE/ct-$id-creds-hash"
      printf '%s|%s|%s|%s' "$HB_ALLOW" "$HB_SHARE_NAME" "$HB_SMB_USER" "$HB_DATA_DIR" | sha256sum | cut -d' ' -f1 > "$STATE/ct-$id-smbconf-hash"
      echo "1.0.0" > "$STATE/ct-$id-version"
      printf 'FRESH=%s PORT=%s SHARE=%s SMB_USER=%s AUTH_USER=%s ALLOW=%s SMB_PASSWORD_SET=%s AUTH_PASSWORD_SET=%s\n' \
        "${HB_FRESH:-0}" "$HB_PORT" "$HB_SHARE_NAME" "$HB_SMB_USER" "$HB_AUTH_USER" "$HB_ALLOW" \
        "$( [[ -n "${HB_SMB_PASSWORD:-}" ]] && echo yes || echo no )" \
        "$( [[ -n "${HB_AUTH_PASSWORD:-}" ]] && echo yes || echo no )" >> "$STATE/setup.log"
      exit 0
    fi
    if [[ "$args" == *"cat /opt/habackup/.version"* ]]; then cat "$STATE/ct-$id-version" 2>/dev/null || echo "1.0.0"; exit 0; fi
    if [[ "$args" == *"sha256sum /etc/samba/smb.conf"* ]]; then
      printf '%s  /etc/samba/smb.conf\n' "$(cat "$STATE/ct-$id-smbconf-hash" 2>/dev/null || echo none)"; exit 0
    fi
    if [[ "$args" == *"sha256sum /root/ha-backup-credentials.txt"* ]]; then
      printf '%s  /root/ha-backup-credentials.txt\n' "$(cat "$STATE/ct-$id-creds-hash" 2>/dev/null || echo none)"; exit 0
    fi
    if [[ "$args" == *".env.runtime"* ]]; then
      for k in HB_PORT HB_SHARE_NAME HB_SMB_USER HB_AUTH_USER HB_ALLOW HB_AUTH_PASSWORD_HASH; do
        if [[ "$args" == *"^${k}="* ]]; then key_of "$STATE/ct-$id-env" "$k"; exit 0; fi
      done
      exit 0
    fi
    if [[ "$args" == *"ha-backup-credentials.txt"* ]]; then
      for k in DASHBOARD_URL DASHBOARD_USER DASHBOARD_PASSWORD SMB_SERVER SMB_SHARE SMB_USER SMB_PASSWORD; do
        if [[ "$args" == *"^${k}="* ]]; then key_of "$STATE/ct-$id-creds" "$k"; exit 0; fi
      done
      exit 0
    fi
    if [[ "$args" == *"D=/srv/ha-backup"* ]]; then
      printf '%s\n' "${MOCK_STATUS_DATA:-3|12M|2026-12-27 15:00 backup.tar}"
      exit 0
    fi
    if [[ "$args" == *"journalctl -u"* ]]; then echo "mock-journal: $args"; exit 0; fi
    if [[ "$args" == *"systemctl status"* || "$args" == *"ss -ltnp"* ]]; then echo "mock-diagnose: $args"; exit 0; fi
    exit 0 ;;
  config)
    id="${1:-}"
    echo "hostname: $(cat "$STATE/ct-$id-name" 2>/dev/null || echo habackup)"
    echo "onboot: $(cat "$STATE/ct-$id-onboot" 2>/dev/null || echo 1)"
    echo "unprivileged: 1"
    echo "features: nesting=1,keyctl=1"
    if [[ -f "$STATE/ct-$id-rootfs" ]]; then echo "rootfs: $(cat "$STATE/ct-$id-rootfs")"; else echo "rootfs: local:vm-${id:-123}-disk-0,size=4G"; fi
    if [[ -f "$STATE/ct-$id-mp0" ]]; then echo "mp0: $(cat "$STATE/ct-$id-mp0")"; fi
    exit 0 ;;
  *) exit 0 ;;
esac
MOCK

cat > "$BIN/pvesm" <<'MOCK'
#!/usr/bin/env bash
if [[ "$*" == *"vztmpl"* ]]; then
  echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
  echo "local             dir     active        71126168        56979492        14146676   80.11%"
  exit 0
fi
case "${MOCK_PVESM:-thin}" in
  thin)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active       104857600        65000000        39845888   38.00%"
    echo "local-lvm     lvmthin     active       307200000        65536000       241664000   21.33%" ;;
  host)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active       104857600        76441190        28416410   72.90%"
    echo "local-lvm     lvmthin     active       165195776       130105344        35190432   79.98%" ;;
  datafull)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active       104857600        94371840        10485760   90.00%"
    echo "local-lvm     lvmthin     active       165195776       145000000        20195776   87.78%" ;;
  full)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active       104857600       103809024        1048576   99.00%"
    echo "local-lvm     lvmthin     active       165195776       163098624         2097152   98.73%" ;;
  bytes)
    echo "Name             Type     Status           Total            Used       Available        %"
    echo "local             dir     active     107374182400     64424509440     42949672960   60.00%"
    echo "local-lvm     lvmthin     active     322122547200     53687091200    268435456000   16.67%" ;;
  inactive)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active       104857600        65000000        39845888   38.00%"
    echo "local-lvm     lvmthin    inactive               0               0               0    0.00%" ;;
  *) exit 1 ;;
esac
MOCK

cat > "$BIN/pveam" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
  available)
    printf 'system          debian-12-standard_12.12-1_amd64.tar.zst\n'
    printf 'system          debian-13-standard_13.6-1_amd64.tar.zst\n'
    printf 'system          debian-13-standard_13.6-1_arm64.tar.zst\n' ;;
  list)
    echo "NAME                                                         SIZE"
    echo 'local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst     123.93MB'
    echo 'local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst     118.00MB' ;;
  download) exit 0 ;;
  update) exit 0 ;;
  *) exit 0 ;;
esac
MOCK

cat > "$BIN/pvesh" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-} ${2:-}" == "get /cluster/nextid" ]]; then echo "\"${MOCK_NEXTID:-123}\""; fi
exit 0
MOCK

cat > "$BIN/qm" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == "status" && -n "${MOCK_VM_ID:-}" && "${2:-}" == "${MOCK_VM_ID}" ]]; then
  echo "status: stopped"; exit 0
fi
exit 1
MOCK

cat > "$BIN/curl" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
args="$*"
url=""; creds=""; want_code=0; fail_mode=0
prev=""
for a in "$@"; do
  if [[ "$a" == http* ]]; then url="$a"; fi
  if [[ "$prev" == "-u" ]]; then creds="$a"; fi
  if [[ "$a" == *"%{http_code}"* ]]; then want_code=1; fi
  if [[ "$a" =~ ^-.*f ]]; then fail_mode=1; fi
  prev="$a"
done
auth_ok=0
if [[ -n "$creds" ]]; then
  cu="${creds%%:*}"; cp="${creds#*:}"
  for f in "$STATE"/ct-*-creds; do
    [[ -f "$f" ]] || continue
    u=$(grep -E '^DASHBOARD_USER=' "$f" | cut -d= -f2- || true)
    p=$(grep -E '^DASHBOARD_PASSWORD=' "$f" | cut -d= -f2- || true)
    if [[ "$u" == "$cu" && "$p" == "$cp" ]]; then auth_ok=1; break; fi
  done
fi
code=200; body='{"status":"ok","app":"habackup","version":"1.0.0"}'
if [[ "$url" == *"/health"* ]]; then
  if [[ "${MOCK_HEALTH_FAIL:-0}" == "1" ]]; then code=503; body=""; fi
elif [[ "$url" == *"/api/status"* ]]; then
  if (( auth_ok == 1 )); then
    code=200; body='{"app":"habackup","version":"1.0.0","share":{"name":"habackup"},"backups":{"count":0,"items":[]},"health":{"state":"empty"}}'
  else
    code=401; body='{"detail":"Anmeldung erforderlich"}'
  fi
elif [[ "$url" == *"/manifest.webmanifest"* || "$url" == *"/sw.js"* ]]; then
  code=200; body='{"name":"HA Backup Server"}'
elif [[ "$url" == *"/assets/"* ]]; then
  code=200; body='console.log("ok")'
else
  if [[ "${MOCK_ROOT_FAIL:-0}" == "1" ]]; then code=503; body=""; fi
fi
if (( want_code == 1 )); then
  printf '%s' "$code"; exit 0
fi
if (( fail_mode == 1 && code >= 400 )); then exit 22; fi
printf '%s' "$body"
exit 0
MOCK

cat > "$BIN/dpkg" <<'MOCK'
#!/usr/bin/env bash
[[ "${1:-}" == "--print-architecture" ]] && echo "${MOCK_ARCH:-amd64}"
exit 0
MOCK

cat > "$BIN/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

cat > "$BIN/chown" <<'MOCK'
#!/usr/bin/env bash
echo "chown $*" >> "${MOCK_STATE:?}/chown.log"
exit 0
MOCK

chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

# Root-Check im Test überspringen (Harness läuft nicht als root).
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$TMP/install-under-test.sh"
UNDER_TEST="$TMP/install-under-test.sh"

# ── Test-Helfer ──────────────────────────────────────────────────────────────
FAILED=0; CHECKS=0; LAST_OUT=""
run_case() { # <name> <erwarteter_exit> <befehl...>
  local name="$1" expected="$2"; shift 2
  local out rc
  set +e
  out=$(timeout 120 "$@" 2>&1); rc=$?
  set -e
  CHECKS=$((CHECKS + 1))
  if [[ "$rc" -ne "$expected" ]]; then
    echo "FAIL: $name (exit $rc, erwartet $expected)"
    printf '%s\n' "$out" | tail -n 30
    FAILED=$((FAILED + 1))
  else
    echo "PASS: $name (exit $rc)"
  fi
  LAST_OUT="$out"
}

expect_contains() { # <name> <haystack> <needle>
  CHECKS=$((CHECKS + 1))
  if [[ "$2" == *"$3"* ]]; then
    echo "PASS: $1"
  else
    echo "FAIL: $1 – fehlt: $3"; FAILED=$((FAILED + 1))
  fi
}

expect_not_contains() { # <name> <haystack> <needle>
  CHECKS=$((CHECKS + 1))
  if [[ "$2" != *"$3"* ]]; then
    echo "PASS: $1"
  else
    echo "FAIL: $1 – unerwartet enthalten: $3"; FAILED=$((FAILED + 1))
  fi
}

check() { # <name> <befehl...>
  local name="$1"; shift
  CHECKS=$((CHECKS + 1))
  if "$@" >/dev/null 2>&1; then echo "PASS: $name"; else echo "FAIL: $name"; FAILED=$((FAILED + 1)); fi
}

reset_state() { rm -f "$STATE"/*; }

# =============================================================================
#  Testfälle
# =============================================================================

# 1) --help
run_case "help" 0 bash "$UNDER_TEST" --help
expect_contains "help zeigt --data-path" "$LAST_OUT" "--data-path <Pfad>"
expect_contains "help zeigt --ha-ip" "$LAST_OUT" "--ha-ip <IP/CIDR>"
expect_contains "help zeigt --smb-password" "$LAST_OUT" "--smb-password"
expect_contains "help zeigt --auth-password" "$LAST_OUT" "--auth-password"
expect_contains "help zeigt --non-interactive" "$LAST_OUT" "--non-interactive"
expect_contains "help zeigt --update" "$LAST_OUT" "--update"
expect_contains "help zeigt HA-Schritt" "$LAST_OUT" "Speicher hinzufügen"
expect_contains "help zeigt UI-Einstellungen" "$LAST_OUT" "Dashboard"

# 2) --print-inner: Substitutionen, Syntax, minimaler PATH
run_case "print-inner" 0 bash "$UNDER_TEST" --print-inner
inner_tmp="$TMP/inner.sh"
printf '%s\n' "$LAST_OUT" > "$inner_tmp"
check "inner script bash -n" bash -n "$inner_tmp"
check "inner script bash -n mit minimalem PATH" env -i PATH=/usr/bin:/bin bash -n "$inner_tmp"
if grep -qE '@[A-Z_]+@' "$inner_tmp"; then
  echo "FAIL: inner script enthält unaufgelöste Platzhalter"; FAILED=$((FAILED + 1))
else
  echo "PASS: inner script ohne unaufgelöste Platzhalter"
fi
CHECKS=$((CHECKS + 1))
expect_contains "inner nutzt Env-Port" "$LAST_OUT" 'PORT="${HB_PORT:?HB_PORT fehlt}"'
expect_contains "inner nutzt Samba-Template-Platzhalter" "$LAST_OUT" '__HB_SHARE__'
expect_contains "inner klont Repo" "$LAST_OUT" 'HatchetMan111/HomeAssistantBackupServer'
expect_contains "inner startet smbd" "$LAST_OUT" 'systemctl restart smbd'
expect_contains "inner startet Dashboard" "$LAST_OUT" 'systemctl restart "$SERVICE_NAME"'
expect_contains "inner installiert Einstellungsdienst" "$LAST_OUT" 'habackup-ctl'
expect_contains "inner nutzt festen Dienstbenutzer" "$LAST_OUT" 'SERVICE_USER="habackup"'
expect_contains "inner Template mit Dienstbenutzer" "$LAST_OUT" '__HB_SERVICE_USER__'
expect_contains "inner wartet auf Helfer-Socket" "$LAST_OUT" '/run/habackup/ctl.sock'
expect_contains "inner installiert Helfer-Unit" "$LAST_OUT" 'deploy/habackup-ctl.service'
run_case "print-inner mit Env-Overrides" 0 env REPO_URL=https://example.test/repo REPO_BRANCH=dev bash "$UNDER_TEST" --print-inner
expect_contains "Override REPO_URL" "$LAST_OUT" 'REPO_URL="https://example.test/repo"'
expect_contains "Override REPO_BRANCH" "$LAST_OUT" 'REPO_BRANCH="dev"'

# 3) Options-Validierung
run_case "ungültiger Port" 1 bash "$UNDER_TEST" --non-interactive --port 99999
expect_contains "Port-Fehler" "$LAST_OUT" "Ungültiger Port"
run_case "ungültige CPU" 1 bash "$UNDER_TEST" --non-interactive --cores 0
expect_contains "CPU-Fehler" "$LAST_OUT" "Ungültige CPU-Anzahl"
run_case "ungültiger RAM" 1 bash "$UNDER_TEST" --non-interactive --memory 128
expect_contains "RAM-Fehler" "$LAST_OUT" "Ungültiger RAM-Wert"
run_case "ungültige Disk" 1 bash "$UNDER_TEST" --non-interactive --disk 1
expect_contains "Disk-Fehler" "$LAST_OUT" "Ungültige Disk-Größe"
run_case "ungültige Datengröße" 1 bash "$UNDER_TEST" --non-interactive --data-size 0
expect_contains "Daten-Fehler" "$LAST_OUT" "Ungültige Datengröße"
run_case "ungültiger Share-Name" 1 bash "$UNDER_TEST" --non-interactive --share 'bad name'
expect_contains "Share-Fehler" "$LAST_OUT" "Ungültiger Share-Name"
run_case "SMB-Benutzer root" 1 bash "$UNDER_TEST" --non-interactive --smb-user root
expect_contains "SMB-User-Fehler" "$LAST_OUT" "nicht root"
run_case "ungültiger SMB-Benutzer" 1 bash "$UNDER_TEST" --non-interactive --smb-user 'BadUser'
expect_contains "SMB-User-Format" "$LAST_OUT" "Ungültiger SMB-Benutzer"
run_case "ungültiger Auth-Benutzer" 1 bash "$UNDER_TEST" --non-interactive --auth-user 'bad user'
expect_contains "Auth-User-Fehler" "$LAST_OUT" "Ungültiger Dashboard-Benutzer"
run_case "SMB-Passwort zu kurz" 1 bash "$UNDER_TEST" --non-interactive --smb-password ab
expect_contains "SMB-PW-Fehler" "$LAST_OUT" "--smb-password:"
run_case "SMB-Passwort mit Leerzeichen" 1 bash "$UNDER_TEST" --non-interactive --smb-password 'mit leer'
expect_contains "SMB-PW-Leerzeichen" "$LAST_OUT" "--smb-password:"
run_case "Auth-Passwort mit Prozent" 1 bash "$UNDER_TEST" --non-interactive --auth-password 'abc%123'
expect_contains "Auth-PW-Prozent" "$LAST_OUT" "--auth-password:"
run_case "ungültige HA-IP" 1 bash "$UNDER_TEST" --non-interactive --ha-ip 999.1.1.1
expect_contains "HA-IP-Fehler" "$LAST_OUT" "Ungültige HA-IP/CIDR"
run_case "ungültige HA-CIDR" 1 bash "$UNDER_TEST" --non-interactive --ha-ip 192.168.1.0/33
expect_contains "HA-CIDR-Fehler" "$LAST_OUT" "Ungültige HA-IP/CIDR"
run_case "relativer Datenpfad" 1 bash "$UNDER_TEST" --non-interactive --data-path mnt/usb
expect_contains "Pfad-relativ" "$LAST_OUT" "Datenpfad muss absolut sein"
run_case "geschützter Datenpfad" 1 bash "$UNDER_TEST" --non-interactive --data-path /etc/ha-backup
expect_contains "Pfad-geschützt" "$LAST_OUT" "geschützten Systembereich"
run_case "Datenpfad mit .." 1 bash "$UNDER_TEST" --non-interactive --data-path /mnt/../etc/x
expect_contains "Pfad-dotdot" "$LAST_OUT" "kein '..'"
run_case "statische IP ohne CIDR" 1 bash "$UNDER_TEST" --non-interactive --ip 192.168.1.50
expect_contains "IP-CIDR-Hinweis" "$LAST_OUT" "als CIDR angeben"
run_case "ungültiges Gateway" 1 bash "$UNDER_TEST" --non-interactive --ip 192.168.1.50/24 --gateway 999.1.1.1
expect_contains "Gateway-Fehler" "$LAST_OUT" "Ungültiges Gateway"
run_case "unbekannte Option" 1 bash "$UNDER_TEST" --quatsch
expect_contains "unbekannte-Option-Fehler" "$LAST_OUT" "Unbekannte Option: --quatsch"

# 4) Install im Thin-Pool-Modus mit festen Zugangsdaten
reset_state
run_case "install thin mit festen Zugangsdaten" 0 env CTID=150 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --smb-password 'SMBPass123' --auth-password 'AuthPass123' \
  --ha-ip 192.168.1.50 --password 'RootPass123'
expect_contains "Rootfs auto local-lvm" "$LAST_OUT" "Rootfs-Storage automatisch gewählt: local-lvm"
expect_contains "Daten auto local-lvm" "$LAST_OUT" "Datenvolumen-Storage automatisch gewählt: local-lvm"
expect_contains "Template 13" "$LAST_OUT" "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
expect_contains "Daten-Mount ok" "$LAST_OUT" "Daten-Mount /srv/ha-backup ist eingebunden"
expect_contains "Web aktiv" "$LAST_OUT" "Service habackup-web ist aktiv"
expect_contains "Samba aktiv" "$LAST_OUT" "Samba (smbd) ist aktiv"
expect_contains "Einstellungsdienst aktiv" "$LAST_OUT" "Einstellungsdienst habackup-ctl ist aktiv (Unix-Socket bereit)"
expect_contains "Health ok" "$LAST_OUT" "Healthcheck: http://10.120.1.99:8080/health = 200"
expect_contains "UI erreichbar" "$LAST_OUT" "Web-UI, Manifest und Service Worker erreichbar"
expect_contains "API 401" "$LAST_OUT" "API ohne Anmeldung gesperrt (HTTP 401)"
expect_contains "API 200" "$LAST_OUT" "API mit Anmeldung erreichbar (HTTP 200)"
expect_contains "Summary URL" "$LAST_OUT" "http://10.120.1.99:8080/"
expect_contains "Summary Share" "$LAST_OUT" '\\10.120.1.99\habackup'
expect_contains "Summary SMB-User" "$LAST_OUT" "SMB-Benutzer        : habackup"
expect_contains "Summary SMB-PW" "$LAST_OUT" "SMB-Passwort        : SMBPass123"
expect_contains "Summary Dashboard-User" "$LAST_OUT" "Dashboard-Benutzer  : admin"
expect_contains "Summary Dashboard-PW" "$LAST_OUT" "Dashboard-Passwort  : AuthPass123"
expect_contains "Summary Root-PW" "$LAST_OUT" "Root-Passwort (CT)  : RootPass123"
expect_contains "Summary Version" "$LAST_OUT" "Version   : 1.0.0 (Installer v1.1.0)"
expect_contains "Summary rootfs" "$LAST_OUT" "Rootfs    : local-lvm:vm-150-disk-0,size=4G"
expect_contains "Summary Daten" "$LAST_OUT" "Daten     : local-lvm:32,mp=/srv/ha-backup"
expect_contains "Summary Update RAW_URL" "$LAST_OUT" "$RAW_URL"
expect_contains "Summary CTID" "$LAST_OUT" "CTID=150"
tail_after=$(printf '%s\n' "$LAST_OUT" | sed -n '/JETZT ANMELDEN/,$p')
expect_contains "Summary endet mit Zugangsdaten" "$tail_after" "Dashboard-Passwort  : AuthPass123"
expect_contains "Summary endet mit SMB-Passwort" "$tail_after" "SMB-Passwort        : SMBPass123"

create_args=$(cat "$STATE/ct-150-create.log" 2>/dev/null || true)
expect_contains "create hostname" "$create_args" "--hostname habackup"
expect_contains "create unprivileged" "$create_args" "--unprivileged 1"
expect_contains "create rootfs" "$create_args" "--rootfs local-lvm:4"
expect_contains "create onboot" "$create_args" "--onboot 1"
expect_contains "create features" "$create_args" "--features nesting=1,keyctl=1"
expect_contains "create description" "$create_args" "--description habackup - github.com/HatchetMan111/HomeAssistantBackupServer"
expect_contains "create password" "$create_args" "--password RootPass123"
expect_contains "create dhcp" "$create_args" "--net0 name=eth0,bridge=vmbr0,ip=dhcp"
expect_contains "create cores 1" "$create_args" "--cores 1"
expect_contains "create memory 512" "$create_args" "--memory 512"
expect_not_contains "create ohne --start" "$create_args" "--start"
expect_contains "pct start aufgerufen" "$(cat "$STATE/start.log" 2>/dev/null || true)" "start 150"
expect_contains "mp0 gesetzt" "$(cat "$STATE/set.log" 2>/dev/null || true)" "--mp0 local-lvm:32,mp=/srv/ha-backup"
expect_contains "onboot gesetzt" "$(cat "$STATE/set.log" 2>/dev/null || true)" "--onboot 1"
expect_contains "setup.log FRESH=1" "$(cat "$STATE/setup.log" 2>/dev/null || true)" "FRESH=1 PORT=8080 SHARE=habackup SMB_USER=habackup AUTH_USER=admin"
expect_contains "setup.log Allowlist HA-IP" "$(cat "$STATE/setup.log" 2>/dev/null || true)" "ALLOW=127.0.0.1 192.168.1.50"
expect_contains "setup.log Passwörter gesetzt" "$(cat "$STATE/setup.log" 2>/dev/null || true)" "SMB_PASSWORD_SET=yes AUTH_PASSWORD_SET=yes"

# 5) Defaults: DHCP, generierte Passwörter, /24-Allowlist
reset_state
run_case "install Defaults generiert Passwörter" 0 env CTID=151 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --password 'RootPass123'
expect_contains "Default-Allowlist /24" "$(cat "$STATE/setup.log" 2>/dev/null || true)" "ALLOW=127.0.0.1 10.120.1.0/24"
smb_pw=$(grep -E '^SMB_PASSWORD=' "$STATE/ct-151-creds" | cut -d= -f2-)
auth_pw=$(grep -E '^DASHBOARD_PASSWORD=' "$STATE/ct-151-creds" | cut -d= -f2-)
CHECKS=$((CHECKS + 1)); [[ "$smb_pw" =~ ^[0-9a-f]{20}$ ]] && echo "PASS: SMB-Passwort 20 Hex" || { echo "FAIL: SMB-Passwort nicht 20 Hex ($smb_pw)"; FAILED=$((FAILED + 1)); }
CHECKS=$((CHECKS + 1)); [[ "$auth_pw" =~ ^[0-9a-f]{20}$ ]] && echo "PASS: Dashboard-Passwort 20 Hex" || { echo "FAIL: Dashboard-Passwort nicht 20 Hex"; FAILED=$((FAILED + 1)); }
expect_contains "Summary zeigt generiertes SMB-PW" "$LAST_OUT" "SMB-Passwort        : ${smb_pw}"
expect_contains "Summary zeigt generiertes Dashboard-PW" "$LAST_OUT" "Dashboard-Passwort  : ${auth_pw}"
expect_contains "Summary zeigt Root-PW" "$LAST_OUT" "Root-Passwort (CT)  : RootPass123"

# 6) Storage-Fallback (host-Modus) + Bytes-Format + Voll/Datafull
reset_state
run_case "host-Modus mit --data-size 8 (Fallback local)" 0 env CTID=152 MOCK_PVESM=host \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Rootfs-Fallback local" "$LAST_OUT" "Rootfs-Storage automatisch gewählt: local (27.1 GB frei)"
expect_contains "Daten-Fallback local" "$LAST_OUT" "Datenvolumen-Storage automatisch gewählt: local (23.1 GB frei)"
expect_contains "mp0 local:8" "$(cat "$STATE/set.log" 2>/dev/null || true)" "--mp0 local:8,mp=/srv/ha-backup"

reset_state
run_case "host-Modus: Datenvolumen 32 GB passt nicht" 1 env CTID=153 MOCK_PVESM=host \
  bash "$UNDER_TEST" --non-interactive --password 'RootPass123'
expect_contains "Abbruch Datenvolumen" "$LAST_OUT" "Kein Storage hat genug Platz für Datenvolumen (32 GB"
expect_contains "Hinweis data-path" "$LAST_OUT" "--data-path /mnt/usb/ha-backup"
CHECKS=$((CHECKS + 1)); [[ ! -f "$STATE/ct-153-create.log" ]] && echo "PASS: kein pct create bei Datenplatzmangel" || { echo "FAIL: pct create trotz Datenplatzmangel"; FAILED=$((FAILED + 1)); }

reset_state
run_case "datafull: Daten passen nicht" 1 env CTID=154 MOCK_PVESM=datafull \
  bash "$UNDER_TEST" --non-interactive --data-size 16 --password 'RootPass123'
expect_contains "Abbruch datafull" "$LAST_OUT" "Kein Storage hat genug Platz für Datenvolumen (16 GB"

reset_state
run_case "alles voll: Rootfs passt nicht" 1 env CTID=155 MOCK_PVESM=full \
  bash "$UNDER_TEST" --non-interactive --password 'RootPass123'
expect_contains "Abbruch Rootfs" "$LAST_OUT" "Kein Storage hat genug Platz für Rootfs (4 GB"

reset_state
run_case "Bytes-Format wählt Thin-Pool" 0 env CTID=156 MOCK_PVESM=bytes \
  bash "$UNDER_TEST" --non-interactive --password 'RootPass123'
expect_contains "Bytes-Parsing 250 GB" "$LAST_OUT" "Rootfs-Storage automatisch gewählt: local-lvm (250.0 GB frei)"

reset_state
run_case "explizite Storages" 0 env CTID=157 MOCK_PVESM=host \
  bash "$UNDER_TEST" --non-interactive --storage local --data-storage local-lvm --data-size 8 --password 'RootPass123'
expect_contains "Warnung Storage explizit" "$LAST_OUT" "Storage 'local' explizit vorgegeben"
expect_contains "Warnung Data-Storage explizit" "$LAST_OUT" "Data-Storage 'local-lvm' explizit vorgegeben"
expect_contains "rootfs explizit local" "$(cat "$STATE/ct-157-create.log" 2>/dev/null || true)" "--rootfs local:4"
expect_contains "mp0 explizit local-lvm" "$(cat "$STATE/set.log" 2>/dev/null || true)" "--mp0 local-lvm:8,mp=/srv/ha-backup"

# 7) --data-path (Bind-Mount, USB-Platte)
USB_DIR="$TMP/usb/ha-backup"; mkdir -p "$TMP/usb"
reset_state
run_case "install mit --data-path" 0 env CTID=158 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-path "$USB_DIR" \
  --smb-password 'SMBPass123' --auth-password 'AuthPass123' --password 'RootPass123'
expect_contains "Host-Pfad Meldung" "$LAST_OUT" "Datenverzeichnis: Host-Pfad $USB_DIR (Bind-Mount nach /srv/ha-backup)"
expect_contains "Datenverzeichnis vorbereitet" "$LAST_OUT" "Datenverzeichnis vorbereitet: $USB_DIR"
expect_contains "mp0 Bind-Mount" "$(cat "$STATE/set.log" 2>/dev/null || true)" "--mp0 ${USB_DIR},mp=/srv/ha-backup,backup=0"
expect_contains "chown Host-Pfad" "$(cat "$STATE/chown.log" 2>/dev/null || true)" "chown -R 100000:100000 $USB_DIR"
CHECKS=$((CHECKS + 1)); [[ -d "$USB_DIR" ]] && echo "PASS: Host-Verzeichnis angelegt" || { echo "FAIL: Host-Verzeichnis fehlt"; FAILED=$((FAILED + 1)); }
expect_contains "Summary Bind-Pfad" "$LAST_OUT" "Daten     : ${USB_DIR},mp=/srv/ha-backup,backup=0"
printf 'vorhandenes-backup' > "$USB_DIR/alt.tar"
run_case "uninstall bei Bind-Mount lässt Daten" 0 env CTID=158 bash "$UNDER_TEST" --uninstall --yes --id 158
expect_contains "Uninstall Hinweis Host bleibt" "$LAST_OUT" "Das Bind-Mount-Verzeichnis $USB_DIR auf dem Host bleibt erhalten"
CHECKS=$((CHECKS + 1)); [[ -f "$USB_DIR/alt.tar" ]] && echo "PASS: Host-Datei nach Uninstall erhalten" || { echo "FAIL: Host-Datei gelöscht"; FAILED=$((FAILED + 1)); }
CHECKS=$((CHECKS + 1)); [[ ! -f "$STATE/ct-158" ]] && echo "PASS: CT 158 entfernt" || { echo "FAIL: CT 158 noch da"; FAILED=$((FAILED + 1)); }

run_case "--data-path ohne Elternverzeichnis" 1 env CTID=159 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-path /nichtvorhanden-hb/ha-backup --password x
expect_contains "Elternverzeichnis fehlt" "$LAST_OUT" "existiert nicht. USB-Platte/NAS zuerst mounten"

# 8) ID-Kollision mit VM
reset_state
run_case "next_free_id überspringt VM-ID" 0 env MOCK_NEXTID=123 MOCK_VM_ID=123 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "ID 124 gewählt" "$LAST_OUT" "CTID      : 124"
CHECKS=$((CHECKS + 1)); [[ -f "$STATE/ct-124-create.log" ]] && echo "PASS: CT 124 angelegt" || { echo "FAIL: CT 124 fehlt"; FAILED=$((FAILED + 1)); }
run_case "explizite VM-ID abgelehnt" 1 env MOCK_VM_ID=130 bash "$UNDER_TEST" --non-interactive --id 130 --password x
expect_contains "VM-ID belegt" "$LAST_OUT" "ID 130 ist bereits belegt"

# 9) Idempotenz: bestehender CT → Update; fremde ID → Abbruch; --force
reset_state
run_case "Erstinstallation für Idempotenz" 0 env CTID=160 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --smb-password 'SMBPass123' --auth-password 'AuthPass123' --password 'RootPass123'
run_case "zweiter Lauf bietet Update an" 0 env CTID=160 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Update statt Neuinstallation" "$LAST_OUT" "Update abgeschlossen"
expect_contains "setup.log zweiter Lauf FRESH=0" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "FRESH=0"
run_case "--force auf eigenen CT setzt neu auf" 0 env CTID=160 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --force --data-size 8 --password 'RootPass123'
expect_contains "--force installiert neu" "$LAST_OUT" "erfolgreich installiert"
expect_contains "--force destroy" "$(cat "$STATE/destroy.log" 2>/dev/null || true)" "destroy 160 --purge"
printf 'fremd' > "$STATE/ct-161-name"; touch "$STATE/ct-161"; echo "rootfs: local:vm-161-disk-0,size=4G" > "$STATE/ct-161-rootfs"
run_case "fremde ID ohne --force abgelehnt" 1 env CTID=161 bash "$UNDER_TEST" --non-interactive --password x
expect_contains "fremde ID Meldung" "$LAST_OUT" "ist bereits belegt (fremd)"
run_case "--force setzt eigenen CT erneut neu auf" 0 env CTID=160 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --force --data-size 8 --password 'RootPass123'
expect_contains "destroy bei --force" "$(cat "$STATE/destroy.log" 2>/dev/null || true)" "destroy 160 --purge"
expect_contains "neu installiert" "$LAST_OUT" "erfolgreich installiert"
expect_contains "setup.log nach force FRESH=1" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "FRESH=1"

# 10) One-Liner-Formen
code=$(cat "$UNDER_TEST")
reset_state
run_case "one-liner mit --" 0 env MOCK_PVESM=thin bash -c "$code" -- --non-interactive --id 170 --data-size 8 --password 'RootPass123'
expect_contains "one-liner mit -- installiert" "$LAST_OUT" "erfolgreich installiert"
reset_state
run_case "one-liner ohne Trenner" 0 env MOCK_PVESM=thin bash -c "$code" --non-interactive --id 171 --data-size 8 --password 'RootPass123'
expect_contains "one-liner ohne Trenner installiert" "$LAST_OUT" "erfolgreich installiert"
reset_state
run_case "one-liner mit überzähligem Anführungszeichen" 0 env MOCK_PVESM=thin bash -c "$code" -- --non-interactive --id 172 --data-size 8 --password 'RootPass123' '"'
expect_contains "one-liner mit Quote installiert" "$LAST_OUT" "erfolgreich installiert"

# 11) Update: Erhalt, gestoppter CT, neue Passwörter, Port, Share, Benutzer, HA-IP
reset_state
run_case "Install für Update-Tests" 0 env CTID=180 MOCK_PVESM=thin \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --ha-ip 192.168.1.50 \
  --smb-password 'SMBPass123' --auth-password 'AuthPass123' --password 'RootPass123'
creds_before=$(sha256sum "$STATE/ct-180-creds" | cut -d' ' -f1)
smbconf_before=$(cat "$STATE/ct-180-smbconf-hash")
run_case "Update ohne Flags erhält alles" 0 env CTID=180 bash "$UNDER_TEST" --update
expect_contains "Update ok" "$LAST_OUT" "Update abgeschlossen"
expect_contains "Update Hashes gleich" "$LAST_OUT" "Samba-Konfiguration und Zugangsdaten unverändert"
expect_contains "Update Summary SMB-PW erhalten" "$LAST_OUT" "SMB-Passwort        : SMBPass123"
expect_contains "Update Summary Dashboard-PW erhalten" "$LAST_OUT" "Dashboard-Passwort  : AuthPass123"
expect_contains "Update setup FRESH=0" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "FRESH=0 PORT=8080 SHARE=habackup SMB_USER=habackup AUTH_USER=admin"
expect_contains "Update setup keine neuen PW" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "SMB_PASSWORD_SET=no AUTH_PASSWORD_SET=no"
CHECKS=$((CHECKS + 1)); [[ "$(sha256sum "$STATE/ct-180-creds" | cut -d' ' -f1)" == "$creds_before" ]] && echo "PASS: Credentials-Datei unverändert" || { echo "FAIL: Credentials verändert"; FAILED=$((FAILED + 1)); }

touch "$STATE/ct-180-stopped"
run_case "Update startet gestoppten CT" 0 env CTID=180 bash "$UNDER_TEST" --update
expect_contains "pct start bei gestopptem CT" "$(cat "$STATE/start.log" 2>/dev/null || true)" "start 180"
expect_contains "Update nach Start ok" "$LAST_OUT" "Update abgeschlossen"

run_case "Update mit --port 9090" 0 env CTID=180 bash "$UNDER_TEST" --update --port 9090
expect_contains "neuer Port in Summary" "$LAST_OUT" "http://10.120.1.99:9090/"
expect_contains "Port in setup.log" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "PORT=9090"
run_case "Status liest Port aus Env" 0 env CTID=180 bash "$UNDER_TEST" --status
expect_contains "Status Port 9090" "$LAST_OUT" "Dashboard : http://10.120.1.99:9090/"
expect_contains "Status Health 200" "$LAST_OUT" "Health    : 200 -> http://10.120.1.99:9090/health"

run_case "Update mit neuem SMB-Passwort" 0 env CTID=180 bash "$UNDER_TEST" --update --smb-password 'NewSMB456'
expect_contains "SMB-PW neu in Summary" "$LAST_OUT" "SMB-Passwort        : NewSMB456"
expect_contains "Auth-PW unverändert in Summary" "$LAST_OUT" "Dashboard-Passwort  : AuthPass123"
expect_contains "Setup neues SMB-PW" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "SMB_PASSWORD_SET=yes AUTH_PASSWORD_SET=no"
expect_contains "Credentials-Hash geändert" "$LAST_OUT" "Konfiguration aktualisiert"
expect_contains "SMB-PW im State neu" "$(grep -E '^SMB_PASSWORD=' "$STATE/ct-180-creds" | cut -d= -f2-)" "NewSMB456"

run_case "Update mit neuem Auth-Passwort" 0 env CTID=180 bash "$UNDER_TEST" --update --auth-password 'NewAuth456'
expect_contains "Auth-PW neu in Summary" "$LAST_OUT" "Dashboard-Passwort  : NewAuth456"
expect_contains "SMB-PW unverändert" "$LAST_OUT" "SMB-Passwort        : NewSMB456"
expect_contains "Setup neues Auth-PW" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "SMB_PASSWORD_SET=no AUTH_PASSWORD_SET=yes"

run_case "Update mit neuem Share-Namen" 0 env CTID=180 bash "$UNDER_TEST" --update --share newshare
expect_contains "Share neu in Summary" "$LAST_OUT" '\\10.120.1.99\newshare'
expect_contains "Share in setup.log" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "SHARE=newshare"
expect_contains "smb.conf-Hash geändert" "$LAST_OUT" "Konfiguration aktualisiert"

run_case "Update SMB-Benutzer ohne Passwort" 1 env CTID=180 bash "$UNDER_TEST" --update --smb-user neueruser
expect_contains "SMB-User-Fehler" "$LAST_OUT" "bitte zusätzlich --smb-password angeben"
run_case "Update SMB-Benutzer mit Passwort" 0 env CTID=180 bash "$UNDER_TEST" --update --smb-user neueruser --smb-password 'NeuPass789'
expect_contains "SMB-User in Summary" "$LAST_OUT" "SMB-Benutzer        : neueruser"
expect_contains "SMB-PW bei neuem User in Summary" "$LAST_OUT" "SMB-Passwort        : NeuPass789"
expect_contains "SMB-User in setup.log" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "SMB_USER=neueruser"

run_case "Update mit HA-IP" 0 env CTID=180 bash "$UNDER_TEST" --update --ha-ip 192.168.2.10
expect_contains "HA-IP im setup.log" "$(tail -n 1 "$STATE/setup.log" 2>/dev/null || true)" "ALLOW=127.0.0.1 192.168.2.10"
expect_contains "smb.conf bei HA-IP geändert" "$LAST_OUT" "Konfiguration aktualisiert"

run_case "Update per Hostname-Suche" 0 env MOCK_PVESM=thin bash "$UNDER_TEST" --update
expect_contains "CT automatisch gefunden" "$LAST_OUT" "Container 180 (habackup) automatisch gefunden"
expect_contains "Update per Suche ok" "$LAST_OUT" "Update abgeschlossen"

run_case "Update auf fehlenden CT" 1 bash "$UNDER_TEST" --update --id 999 --non-interactive
expect_contains "Update fehlender CT" "$LAST_OUT" "existiert nicht"

# 12) Status
run_case "Status laufend" 0 env CTID=180 bash "$UNDER_TEST" --status
expect_contains "Status running" "$LAST_OUT" "Zustand   : running"
expect_contains "Status Dienste" "$LAST_OUT" "Dienste   : habackup-web=active, smbd=active"
expect_contains "Status Version" "$LAST_OUT" "Version   : 1.0.0 (Installer v1.1.0)"
expect_contains "Status IP" "$LAST_OUT" "IP        : 10.120.1.99"
expect_contains "Status Freigabe" "$LAST_OUT" 'Freigabe  : \\10.120.1.99\newshare (Benutzer neueruser)'
expect_contains "Status Backups" "$LAST_OUT" "Backups   : 3 Dateien, 12M, neuestes: 2026-12-27 15:00 backup.tar"
expect_contains "Status Zugang" "$LAST_OUT" "/root/ha-backup-credentials.txt"

touch "$STATE/ct-180-stopped"
run_case "Status gestoppt" 1 env CTID=180 bash "$UNDER_TEST" --status
expect_contains "Status stopped" "$LAST_OUT" "Zustand   : stopped"
expect_contains "Status gestoppt Dienste" "$LAST_OUT" "habackup-web=inactive, smbd=inactive"
rm -f "$STATE/ct-180-stopped"
run_case "Status per Hostname-Suche" 0 env bash "$UNDER_TEST" --status
expect_contains "Status gefunden" "$LAST_OUT" "Container 180 (habackup) automatisch gefunden"
run_case "Status fehlender CT" 1 bash "$UNDER_TEST" --status --id 999 --non-interactive
expect_contains "Status fehlender CT Meldung" "$LAST_OUT" "existiert nicht"

# 13) Uninstall
run_case "Uninstall ohne --yes (non-interactive)" 1 bash "$UNDER_TEST" --uninstall --non-interactive --id 180
expect_contains "Uninstall braucht --yes" "$LAST_OUT" "benötigt --yes"
run_case "Uninstall mit --yes" 0 bash "$UNDER_TEST" --uninstall --yes --id 180
expect_contains "Uninstall destroy" "$(cat "$STATE/destroy.log" 2>/dev/null || true)" "destroy 180 --purge"
expect_contains "Uninstall ok" "$LAST_OUT" "Container 180 (HA Backup Server) entfernt"
CHECKS=$((CHECKS + 1)); [[ ! -f "$STATE/ct-180" ]] && echo "PASS: CT 180 entfernt" || { echo "FAIL: CT 180 noch da"; FAILED=$((FAILED + 1)); }
run_case "Uninstall fehlender CT" 1 bash "$UNDER_TEST" --uninstall --yes --id 180 --non-interactive
expect_contains "Uninstall fehlender CT" "$LAST_OUT" "existiert nicht"

# 14) Fehlerkette, Verify-Fehler, Mount-Fehler
reset_state
run_case "pct create schlägt fehl → Fehlerkette" 1 env CTID=190 MOCK_PVESM=thin MOCK_FAIL_CREATE=1 \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Fehlerkette Header" "$LAST_OUT" "==================== FEHLER ===================="
expect_contains "Fehlerkette Exit-Code" "$LAST_OUT" "Exit-Code : 1"
expect_contains "Fehlerkette Phase" "$LAST_OUT" "Phase     : Container-Erstellung"
expect_contains "Fehlerkette Befehl" "$LAST_OUT" "Befehl    : pct create"
expect_contains "Fehlerkette CTID" "$LAST_OUT" "CTID      : 190"

reset_state
run_case "Web-Service down → Verify schlägt fehl" 1 env CTID=191 MOCK_PVESM=thin MOCK_WEB_FAIL=1 \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Verify Service-Fehler" "$LAST_OUT" "Service habackup-web ist NICHT aktiv"
expect_contains "Verify Diagnose" "$LAST_OUT" "Installation unvollständig"

reset_state
run_case "Mount fehlt → Verify schlägt fehl" 1 env CTID=192 MOCK_PVESM=thin MOCK_NO_MOUNT=1 \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Verify Mount-Fehler" "$LAST_OUT" "Daten-Mount /srv/ha-backup fehlt"

reset_state
run_case "Healthcheck down → Verify schlägt fehl" 1 env CTID=193 MOCK_PVESM=thin MOCK_HEALTH_FAIL=1 \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Verify Health-Fehler" "$LAST_OUT" "antwortet nach 120 s nicht auf Port 8080"

# 15) Inner-Script-Fehler wird durchgereicht
reset_state
run_case "Inner-Script-Fehler → Abbruch" 1 env CTID=194 MOCK_PVESM=thin MOCK_SETUP_FAIL=1 \
  bash "$UNDER_TEST" --non-interactive --data-size 8 --password 'RootPass123'
expect_contains "Inner-Fehler sichtbar" "$LAST_OUT" "absichtlicher Fehler"
expect_contains "Inner-Fehler Code 1" "$LAST_OUT" "Exit-Code : 1"

echo
echo "=============================================="
echo "Checks: $CHECKS, Fehler: $FAILED"
echo "=============================================="
[[ "$FAILED" -eq 0 ]]
