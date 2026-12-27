import { useEffect, useState } from 'react'
import { Icon } from './icons'
import { Alert, CopyButton, PasswordField, PasswordGenerator, TextField, generatePassword } from './components'

const SHARE_RE = /^[A-Za-z0-9._-]{1,40}$/
const SMB_USER_RE = /^[a-z_][a-z0-9_-]{0,30}$/
const AUTH_USER_RE = /^[A-Za-z0-9._-]{1,64}$/
const SECRET_RE = /^[A-Za-z0-9._@+=:,/\-]{4,128}$/
const IPV4_CIDR_RE = /^(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?:\/[0-9]{1,2})?$/

const SECRET_HINT = '4–128 Zeichen aus a–z, A–Z, 0–9 und . _ @ + = : , / - (keine Leerzeichen).'

function validAllowToken(token) {
  if (!IPV4_CIDR_RE.test(token)) return false
  const [ip, prefix] = token.split('/')
  if (!ip.split('.').every((part) => Number(part) >= 0 && Number(part) <= 255)) return false
  if (prefix !== undefined && (Number(prefix) < 0 || Number(prefix) > 32)) return false
  return true
}

function tokenizeAllow(raw) {
  return raw.trim().split(/[\s,;]+/).filter(Boolean)
}

function useFeedback() {
  const [feedback, setFeedback] = useState(null)
  const showError = (message) => setFeedback({ kind: 'error', message })
  const showSuccess = (message) => setFeedback({ kind: 'success', message })
  const clear = () => setFeedback(null)
  return { feedback, showError, showSuccess, clear }
}

function Feedback({ feedback, testId }) {
  if (!feedback) return null
  return (
    <Alert kind={feedback.kind} testId={testId}>
      {feedback.message}
    </Alert>
  )
}

function ConfirmBox({ text, onConfirm, onCancel, confirmTestId, cancelTestId }) {
  return (
    <div className="confirm-box" role="group" aria-label="Bestätigung">
      <p>{text}</p>
      <div className="confirm-actions">
        <button type="button" className="btn btn-primary btn-inline" onClick={onConfirm} data-testid={confirmTestId}>
          <Icon name="check" size={16} /> Ja, übernehmen
        </button>
        <button type="button" className="btn btn-quiet" onClick={onCancel} data-testid={cancelTestId}>
          Abbrechen
        </button>
      </div>
    </div>
  )
}

function SambaSettingsCard({ settings, onSave, onCredentialsChanged }) {
  const [share, setShare] = useState(settings.share_name)
  const [smbUser, setSmbUser] = useState(settings.smb_user)
  const [allow, setAllow] = useState(settings.allow)
  const [password, setPassword] = useState('')
  const [confirming, setConfirming] = useState(false)
  const [saving, setSaving] = useState(false)
  const { feedback, showError, showSuccess, clear } = useFeedback()

  useEffect(() => {
    setShare(settings.share_name)
    setSmbUser(settings.smb_user)
    setAllow(settings.allow)
    setPassword('')
    setConfirming(false)
  }, [settings.share_name, settings.smb_user, settings.allow])

  function validate() {
    if (!SHARE_RE.test(share)) return 'Ungültiger Share-Name (a–z, A–Z, 0–9, . _ -, max. 40 Zeichen).'
    if (!SMB_USER_RE.test(smbUser) || smbUser === 'root') return 'Ungültiger SMB-Benutzer (a–z, 0–9, _ -, klein, max. 31 Zeichen, nicht root).'
    const tokens = tokenizeAllow(allow)
    if (tokens.length === 0) return 'Bitte mindestens eine erlaubte HA-IP oder ein Subnetz angeben.'
    if (tokens.length > 32) return 'Zu viele Einträge in der Allowlist (max. 32).'
    const invalid = tokens.find((token) => !validAllowToken(token))
    if (invalid) return `Ungültige IP/CIDR: ${invalid} (Beispiel: 192.168.1.20 oder 192.168.1.0/24).`
    if (password && !SECRET_RE.test(password)) return `SMB-Passwort: ${SECRET_HINT}`
    if (smbUser !== settings.smb_user && !password) return 'Für einen neuen SMB-Benutzer ist ein neues SMB-Passwort erforderlich.'
    return ''
  }

  async function doSave() {
    setSaving(true)
    clear()
    try {
      const changedShareOrUser = share !== settings.share_name || smbUser !== settings.smb_user
      const result = await onSave({ share_name: share, smb_user: smbUser, allow, smb_password: password })
      setPassword('')
      setConfirming(false)
      const parts = ['Samba-Einstellungen gespeichert und über SMB getestet.']
      if (result?.password_changed) parts.push('Das neue SMB-Passwort ist aktiv.')
      if (changedShareOrUser) parts.push('Bitte Freigabe/Benutzer in Home Assistant unter „Speicher“ anpassen.')
      showSuccess(parts.join(' '))
      if (result?.password_changed && onCredentialsChanged) onCredentialsChanged()
    } catch (error) {
      setConfirming(false)
      showError(error.message || 'Speichern fehlgeschlagen.')
    } finally {
      setSaving(false)
    }
  }

  function handleSubmit(event) {
    event.preventDefault()
    clear()
    const problem = validate()
    if (problem) {
      showError(problem)
      return
    }
    if (share !== settings.share_name || smbUser !== settings.smb_user) {
      setConfirming(true)
      return
    }
    doSave()
  }

  return (
    <section className="card settings-card" data-testid="settings-samba" aria-labelledby="set-samba-title">
      <div className="card-head">
        <div>
          <h2 className="card-title" id="set-samba-title">
            <Icon name="share" size={17} /> Samba-Freigabe
          </h2>
          <p className="card-sub">Freigabe, SMB-Login und die erlaubten Home-Assistant-IPs. Änderungen werden sofort angewendet und getestet.</p>
        </div>
      </div>
      <form onSubmit={handleSubmit} noValidate>
        <div className="form-grid">
          <TextField
            id="set-share"
            label="Share-Name"
            value={share}
            onChange={(value) => {
              setShare(value)
              setConfirming(false)
              clear()
            }}
            hint="Name der SMB-Freigabe, z. B. habackup."
            testId="set-share"
            required
          />
          <TextField
            id="set-smb-user"
            label="SMB-Benutzer"
            value={smbUser}
            onChange={(value) => {
              setSmbUser(value)
              setConfirming(false)
              clear()
            }}
            hint="Kleinbuchstaben, Ziffern, _ und -, z. B. habackup."
            testId="set-smb-user"
            required
          />
        </div>
        <TextField
          id="set-allow"
          label="Erlaubte HA-IPs / Subnetze"
          value={allow}
          onChange={(value) => {
            setAllow(value)
            clear()
          }}
          placeholder="127.0.0.1 192.168.178.0/24"
          hint="Mehrere Einträge mit Leerzeichen oder Komma trennen. 127.0.0.1 wird automatisch ergänzt; alles andere wird von Samba abgelehnt."
          testId="set-allow"
          required
        />
        <PasswordField
          id="set-smb-password"
          label="Neues SMB-Passwort (optional)"
          value={password}
          onChange={(value) => {
            setPassword(value)
            clear()
          }}
          hint={`Leer lassen = aktuelles Passwort behalten. Bei neuem SMB-Benutzer erforderlich. ${SECRET_HINT}`}
          testId="set-smb-password"
        />
        <PasswordGenerator
          value={password}
          onGenerate={() => setPassword(generatePassword(16))}
          disabled={saving}
          testId="generate-smb-password"
        />
        {confirming && (
          <ConfirmBox
            text={`Freigabe/Benutzer ändern (Share „${share}“, Benutzer „${smbUser}“)? Home Assistant muss danach unter Einstellungen → System → Speicher angepasst werden.`}
            onConfirm={doSave}
            onCancel={() => setConfirming(false)}
            confirmTestId="confirm-samba"
            cancelTestId="cancel-samba"
          />
        )}
        <Feedback feedback={feedback} testId="samba-feedback" />
        <div className="form-actions">
          <button type="submit" className="btn btn-primary btn-inline" disabled={saving} data-testid="save-samba">
            {saving ? (
              <>
                <Icon name="refresh" size={16} className="spin" /> Speichere & teste SMB …
              </>
            ) : (
              <>
                <Icon name="check" size={16} /> Samba speichern
              </>
            )}
          </button>
        </div>
      </form>
    </section>
  )
}

function DashboardSettingsCard({ settings, onSave, onCredentialsChanged }) {
  const [authUser, setAuthUser] = useState(settings.auth_user)
  const [currentPassword, setCurrentPassword] = useState('')
  const [newPassword, setNewPassword] = useState('')
  const [newPassword2, setNewPassword2] = useState('')
  const [saving, setSaving] = useState(false)
  const { feedback, showError, showSuccess, clear } = useFeedback()

  useEffect(() => {
    setAuthUser(settings.auth_user)
  }, [settings.auth_user])

  function generate() {
    const generated = generatePassword(16)
    setNewPassword(generated)
    setNewPassword2(generated)
    clear()
  }

  function validate() {
    if (!AUTH_USER_RE.test(authUser)) return 'Ungültiger Dashboard-Benutzer (a–z, A–Z, 0–9, . _ -, max. 64 Zeichen).'
    if (!currentPassword) return 'Bitte das aktuelle Dashboard-Passwort eingeben.'
    if (newPassword || newPassword2) {
      if (newPassword !== newPassword2) return 'Die beiden neuen Passwörter stimmen nicht überein.'
      if (!SECRET_RE.test(newPassword)) return `Neues Dashboard-Passwort: ${SECRET_HINT}`
    }
    return ''
  }

  async function handleSubmit(event) {
    event.preventDefault()
    clear()
    const problem = validate()
    if (problem) {
      showError(problem)
      return
    }
    setSaving(true)
    try {
      const result = await onSave({ auth_user: authUser, current_password: currentPassword, new_password: newPassword })
      setCurrentPassword('')
      setNewPassword('')
      setNewPassword2('')
      showSuccess(
        result?.password_changed
          ? 'Dashboard-Zugang gespeichert. Das neue Passwort gilt ab sofort – du bleibst angemeldet.'
          : 'Dashboard-Benutzer gespeichert. Du bleibst angemeldet.'
      )
      if (onCredentialsChanged) onCredentialsChanged()
    } catch (error) {
      showError(error.message || 'Speichern fehlgeschlagen.')
    } finally {
      setSaving(false)
    }
  }

  return (
    <section className="card settings-card" data-testid="settings-dashboard" aria-labelledby="set-dashboard-title">
      <div className="card-head">
        <div>
          <h2 className="card-title" id="set-dashboard-title">
            <Icon name="lock" size={17} /> Dashboard-Zugang
          </h2>
          <p className="card-sub">Benutzername und Passwort für dieses Dashboard. Zur Sicherheit ist das aktuelle Passwort erforderlich.</p>
        </div>
      </div>
      <form onSubmit={handleSubmit} noValidate>
        <TextField
          id="set-auth-user"
          label="Dashboard-Benutzer"
          value={authUser}
          onChange={(value) => {
            setAuthUser(value)
            clear()
          }}
          testId="set-auth-user"
          required
        />
        <PasswordField
          id="set-auth-current"
          label="Aktuelles Dashboard-Passwort"
          value={currentPassword}
          onChange={(value) => {
            setCurrentPassword(value)
            clear()
          }}
          autoComplete="current-password"
          testId="set-auth-current"
          required
        />
        <PasswordField
          id="set-auth-new"
          label="Neues Passwort (optional)"
          value={newPassword}
          onChange={(value) => {
            setNewPassword(value)
            clear()
          }}
          hint="Leer lassen = Passwort behalten."
          testId="set-auth-new"
        />
        <PasswordField
          id="set-auth-new2"
          label="Neues Passwort wiederholen"
          value={newPassword2}
          onChange={(value) => {
            setNewPassword2(value)
            clear()
          }}
          testId="set-auth-new2"
        />
        <PasswordGenerator value={newPassword} onGenerate={generate} disabled={saving} testId="generate-dashboard-password" />
        <Feedback feedback={feedback} testId="dashboard-feedback" />
        <div className="form-actions">
          <button type="submit" className="btn btn-primary btn-inline" disabled={saving} data-testid="save-dashboard">
            {saving ? (
              <>
                <Icon name="refresh" size={16} className="spin" /> Speichere …
              </>
            ) : (
              <>
                <Icon name="check" size={16} /> Zugang ändern
              </>
            )}
          </button>
        </div>
      </form>
    </section>
  )
}

function LimitsSettingsCard({ settings, onSave }) {
  const [warn, setWarn] = useState(String(settings.warn_hours ?? 36))
  const [error, setError] = useState(String(settings.error_hours ?? 168))
  const [saving, setSaving] = useState(false)
  const { feedback, showError, showSuccess, clear } = useFeedback()

  useEffect(() => {
    setWarn(String(settings.warn_hours ?? 36))
    setError(String(settings.error_hours ?? 168))
  }, [settings.warn_hours, settings.error_hours])

  const warnNum = Number(String(warn).replace(',', '.'))
  const errorNum = Number(String(error).replace(',', '.'))
  const previewOk = Number.isFinite(warnNum) && Number.isFinite(errorNum) && warnNum >= 1 && errorNum >= warnNum

  function validate() {
    if (!Number.isFinite(warnNum) || !Number.isFinite(errorNum)) return 'Bitte Zahlen für Warn- und Fehlerschwelle eingeben.'
    if (warnNum < 1 || warnNum > 8760) return 'Warnschwelle muss zwischen 1 und 8760 Stunden liegen.'
    if (errorNum < warnNum || errorNum > 8760) return 'Fehlerschwelle muss zwischen Warnschwelle und 8760 Stunden liegen.'
    return ''
  }

  async function handleSubmit(event) {
    event.preventDefault()
    clear()
    const problem = validate()
    if (problem) {
      showError(problem)
      return
    }
    setSaving(true)
    try {
      await onSave({ warn_hours: warnNum, error_hours: errorNum })
      showSuccess('Ampelschwellen gespeichert.')
    } catch (err) {
      showError(err.message || 'Speichern fehlgeschlagen.')
    } finally {
      setSaving(false)
    }
  }

  return (
    <section className="card settings-card" data-testid="settings-limits" aria-labelledby="set-limits-title">
      <div className="card-head">
        <div>
          <h2 className="card-title" id="set-limits-title">
            <Icon name="clock" size={17} /> Backup-Ampel
          </h2>
          <p className="card-sub">Ab welchem Alter des letzten Backups die Anzeige von grün auf gelb und von gelb auf rot wechselt.</p>
        </div>
      </div>
      <form onSubmit={handleSubmit} noValidate>
        <div className="form-grid form-grid-2">
          <TextField
            id="set-warn-hours"
            label="Warnschwelle (Stunden)"
            type="number"
            value={warn}
            onChange={(value) => {
              setWarn(value)
              clear()
            }}
            min="1"
            max="8760"
            step="1"
            testId="set-warn-hours"
            required
          />
          <TextField
            id="set-error-hours"
            label="Fehlerschwelle (Stunden)"
            type="number"
            value={error}
            onChange={(value) => {
              setError(value)
              clear()
            }}
            min="1"
            max="8760"
            step="1"
            testId="set-error-hours"
            required
          />
        </div>
        <div className="limits-preview">
          <span className="badge state-ok">Grün</span> bis {previewOk ? `${warnNum} Std.` : '–'}
          <span className="limits-arrow">→</span>
          <span className="badge state-warn">Gelb</span> bis {previewOk ? `${errorNum} Std.` : '–'}
          <span className="limits-arrow">→</span>
          <span className="badge state-error">Rot</span> danach
        </div>
        <Feedback feedback={feedback} testId="limits-feedback" />
        <div className="form-actions">
          <button type="submit" className="btn btn-primary btn-inline" disabled={saving} data-testid="save-limits">
            {saving ? (
              <>
                <Icon name="refresh" size={16} className="spin" /> Speichere …
              </>
            ) : (
              <>
                <Icon name="check" size={16} /> Schwellen speichern
              </>
            )}
          </button>
        </div>
      </form>
    </section>
  )
}

function PortSettingsCard({ settings, onSave }) {
  const [port, setPort] = useState(String(settings.port))
  const [confirming, setConfirming] = useState(false)
  const [saving, setSaving] = useState(false)
  const { feedback, showError, showSuccess, clear } = useFeedback()

  useEffect(() => {
    setPort(String(settings.port))
    setConfirming(false)
  }, [settings.port])

  function validate() {
    if (!/^\d+$/.test(port.trim())) return 'Bitte einen ganzzahligen Port angeben.'
    const value = Number(port)
    if (value < 1024 || value > 65535) return 'Port muss zwischen 1024 und 65535 liegen.'
    return ''
  }

  async function doSave() {
    const value = Number(port)
    setSaving(true)
    clear()
    try {
      const result = await onSave({ port: value })
      setConfirming(false)
      if (result?.restart_scheduled) {
        showSuccess(`Port ${value} gespeichert – das Dashboard startet neu und ist gleich unter der neuen Adresse erreichbar.`)
      } else {
        showSuccess('Port ist unverändert.')
      }
    } catch (error) {
      setConfirming(false)
      showError(error.message || 'Speichern fehlgeschlagen.')
    } finally {
      setSaving(false)
    }
  }

  function handleSubmit(event) {
    event.preventDefault()
    clear()
    const problem = validate()
    if (problem) {
      showError(problem)
      return
    }
    if (Number(port) !== Number(settings.port)) {
      setConfirming(true)
      return
    }
    doSave()
  }

  return (
    <section className="card settings-card" data-testid="settings-port" aria-labelledby="set-port-title">
      <div className="card-head">
        <div>
          <h2 className="card-title" id="set-port-title">
            <Icon name="server" size={17} /> Dashboard-Port
          </h2>
          <p className="card-sub">Port des Dashboards (1024–65535). Nach einer Änderung startet nur das Dashboard neu und wechselt auf die neue Adresse.</p>
        </div>
      </div>
      <form onSubmit={handleSubmit} noValidate>
        <TextField
          id="set-port"
          label="Port"
          type="number"
          value={port}
          onChange={(value) => {
            setPort(value)
            setConfirming(false)
            clear()
          }}
          min="1024"
          max="65535"
          step="1"
          hint={`Aktuell: http://${window.location.hostname}:${settings.port}/`}
          testId="set-port"
          required
        />
        {confirming && (
          <ConfirmBox
            text={`Dashboard auf Port ${port} umstellen? Die aktuelle Verbindung wird getrennt und die Seite wechselt automatisch zu http://${window.location.hostname}:${port}/.`}
            onConfirm={doSave}
            onCancel={() => setConfirming(false)}
            confirmTestId="confirm-port"
            cancelTestId="cancel-port"
          />
        )}
        <Feedback feedback={feedback} testId="port-feedback" />
        <div className="form-actions">
          <button type="submit" className="btn btn-primary btn-inline" disabled={saving} data-testid="save-port">
            {saving ? (
              <>
                <Icon name="refresh" size={16} className="spin" /> Speichere …
              </>
            ) : (
              <>
                <Icon name="check" size={16} /> Port speichern
              </>
            )}
          </button>
        </div>
      </form>
    </section>
  )
}

function InfoCard({ settings }) {
  return (
    <section className="card settings-card" data-testid="settings-info" aria-labelledby="set-info-title">
      <h2 className="card-title" id="set-info-title">
        <Icon name="info" size={17} /> Container &amp; Version
      </h2>
      <dl className="info-list">
        <div>
          <dt>Version</dt>
          <dd>v{settings.version}</dd>
        </div>
        <div>
          <dt>Hostname</dt>
          <dd className="mono">{settings.hostname}</dd>
        </div>
        <div>
          <dt>Server-IP</dt>
          <dd className="mono">{settings.server_ip || 'unbekannt'}</dd>
        </div>
        <div>
          <dt>Datenverzeichnis</dt>
          <dd className="mono">{settings.data_dir}</dd>
        </div>
      </dl>
      <p className="card-note">
        Container-ID, IP-Adresse, CPU/RAM, Storage und Root-Passwort werden auf dem Proxmox-Host beim Installieren festgelegt. Alle
        Einstellungen für Samba, Home Assistant, Dashboard-Zugang, Ampel und Port findest du hier im Browser.
      </p>
    </section>
  )
}

export function SettingsView({ settings, loadError, onReload, onSaveSamba, onSaveDashboard, onSaveLimits, onSavePort, onCredentialsChanged }) {
  if (!settings) {
    return (
      <div className="settings-wrap">
        {loadError ? (
          <Alert kind="error">
            <span>{loadError}</span>
            <button type="button" className="btn btn-soft" onClick={onReload}>
              <Icon name="refresh" size={15} /> Erneut laden
            </button>
          </Alert>
        ) : (
          <div className="inline-loading" role="status">
            <span className="spinner spinner-sm" aria-hidden="true" /> Einstellungen werden geladen …
          </div>
        )}
      </div>
    )
  }

  return (
    <div className="settings-wrap" data-testid="settings-view">
      <div className="page-head">
        <div>
          <h2 className="page-title">Einstellungen</h2>
          <p className="page-sub">Alles direkt im Browser ändern – ohne SSH, ohne Neustart des Containers.</p>
        </div>
        <button type="button" className="btn btn-soft" onClick={onReload} data-testid="reload-settings">
          <Icon name="refresh" size={15} /> Aktualisieren
        </button>
      </div>
      <div className="settings-layout">
        <div className="settings-col">
          <SambaSettingsCard settings={settings} onSave={onSaveSamba} onCredentialsChanged={onCredentialsChanged} />
          <LimitsSettingsCard settings={settings} onSave={onSaveLimits} />
          <InfoCard settings={settings} />
        </div>
        <div className="settings-col">
          <DashboardSettingsCard settings={settings} onSave={onSaveDashboard} onCredentialsChanged={onCredentialsChanged} />
          <PortSettingsCard settings={settings} onSave={onSavePort} />
        </div>
      </div>
    </div>
  )
}
