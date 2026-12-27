import { useCallback, useEffect, useRef, useState } from 'react'
import { Icon } from './icons'
import { formatAge, formatBytes, formatClock, formatDate, formatHours, formatPercent } from './lib/format'

const AUTH_KEY = 'habackup.auth.v1'
const SNAPSHOT_KEY = 'habackup.snapshot.v1'
const REFRESH_MS = 30_000
const REPO_URL = 'https://github.com/HatchetMan111/HomeAssistantBackupServer'

function encodeBasic(user, password) {
  const bytes = new TextEncoder().encode(`${user}:${password}`)
  let binary = ''
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i])
  return btoa(binary)
}

function readSession(key) {
  try {
    return JSON.parse(sessionStorage.getItem(key) || 'null')
  } catch {
    return null
  }
}

function writeSession(key, value) {
  try {
    if (value === null || value === undefined) sessionStorage.removeItem(key)
    else sessionStorage.setItem(key, JSON.stringify(value))
  } catch {
    // sessionStorage kann in privaten Modi blockiert sein – dann bleibt die App online nutzbar.
  }
}

async function copyText(value) {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(value)
      return true
    }
  } catch {
    // Fallback unten
  }
  try {
    const area = document.createElement('textarea')
    area.value = value
    area.setAttribute('readonly', '')
    area.style.position = 'fixed'
    area.style.opacity = '0'
    document.body.appendChild(area)
    area.select()
    const ok = document.execCommand('copy')
    document.body.removeChild(area)
    return ok
  } catch {
    return false
  }
}

function CopyButton({ value, label = 'Kopieren' }) {
  const [copied, setCopied] = useState(false)
  const timer = useRef(null)
  useEffect(() => () => clearTimeout(timer.current), [])
  async function handleCopy() {
    const ok = await copyText(value)
    if (!ok) return
    setCopied(true)
    clearTimeout(timer.current)
    timer.current = setTimeout(() => setCopied(false), 1800)
  }
  return (
    <button type="button" className="copy-btn" onClick={handleCopy} aria-label={`${label}: ${value}`}>
      <Icon name={copied ? 'check' : 'copy'} size={14} />
      <span>{copied ? 'Kopiert' : label}</span>
    </button>
  )
}

function Brand({ compact = false }) {
  return (
    <div className={`brand ${compact ? 'brand-compact' : ''}`}>
      <div className="brand-mark" aria-hidden="true">
        <Icon name="shield" size={compact ? 30 : 25} strokeWidth={2.1} />
      </div>
      <div>
        <h1>HA Backup Server</h1>
        <p className="topbar-sub">Backup-Ziel für Home Assistant</p>
      </div>
    </div>
  )
}

function LoginScreen({ onSubmit, loading, error }) {
  const [username, setUsername] = useState('admin')
  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)

  function handleSubmit(event) {
    event.preventDefault()
    if (!username.trim() || !password) return
    onSubmit(username.trim(), password)
  }

  return (
    <div className="login-wrap">
      <div className="login-card">
        <div className="login-brand">
          <Brand compact />
        </div>
        <h2 className="login-title">Anmelden</h2>
        <p className="login-sub">Melde dich an, um Speicher, Backups und den Status deines Backup-Ziels zu sehen.</p>
        <form onSubmit={handleSubmit} data-testid="login-form" noValidate>
          <div className="field">
            <label htmlFor="login-user">Benutzername</label>
            <input
              id="login-user"
              name="username"
              type="text"
              autoComplete="username"
              autoCapitalize="none"
              spellCheck="false"
              value={username}
              onChange={(event) => setUsername(event.target.value)}
              disabled={loading}
              required
            />
          </div>
          <div className="field">
            <label htmlFor="login-password">Passwort</label>
            <div className="password-wrap">
              <input
                id="login-password"
                name="password"
                type={showPassword ? 'text' : 'password'}
                autoComplete="current-password"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
                disabled={loading}
                required
              />
              <button
                type="button"
                className="pw-toggle"
                onClick={() => setShowPassword((value) => !value)}
                aria-label={showPassword ? 'Passwort verbergen' : 'Passwort anzeigen'}
                aria-pressed={showPassword}
              >
                <Icon name={showPassword ? 'eyeOff' : 'eye'} size={19} />
              </button>
            </div>
          </div>
          {error && (
            <div className="login-error" role="alert" data-testid="login-error">
              <Icon name="alert" size={16} />
              <span>{error}</span>
            </div>
          )}
          <button type="submit" className="btn btn-primary" disabled={loading || !username.trim() || !password} data-testid="login-submit">
            {loading ? (
              <>
                <Icon name="refresh" size={17} className="spin" /> Anmelden …
              </>
            ) : (
              <>
                <Icon name="lock" size={17} /> Anmelden
              </>
            )}
          </button>
        </form>
        <p className="login-note">
          <Icon name="key" size={16} />
          <span>
            Zugangsdaten stehen in der Installer-Zusammenfassung oder unter <code>/root/ha-backup-credentials.txt</code> im Container.
          </span>
        </p>
      </div>
    </div>
  )
}

function TopBar({ onRefresh, refreshing, onLogout }) {
  return (
    <header className="topbar">
      <div className="container topbar-inner">
        <Brand />
        <div className="topbar-actions">
          <button type="button" className="btn" onClick={onRefresh} disabled={refreshing} aria-label="Status aktualisieren" data-testid="refresh-button">
            <Icon name="refresh" size={17} className={refreshing ? 'spin' : ''} />
            <span className="btn-label">Aktualisieren</span>
          </button>
          <button type="button" className="btn btn-quiet" onClick={onLogout} aria-label="Abmelden" data-testid="logout-button">
            <Icon name="logout" size={17} />
            <span className="btn-label">Abmelden</span>
          </button>
        </div>
      </div>
    </header>
  )
}

function StatusCard({ status }) {
  const health = status.health
  const newest = status.backups.newest
  return (
    <section className="card card-status" data-testid="status-card" aria-labelledby="status-title">
      <h2 className="card-title" id="status-title">
        <Icon name="shield" size={17} /> Backup-Status
      </h2>
      <div className="status-head">
        <span className={`badge state-${health.state}`} data-testid="health-badge">
          <span className="dot" />
          {health.label}
        </span>
        <span className="status-count">{status.backups.count === 1 ? '1 Backup auf dem Share' : `${status.backups.count} Backups auf dem Share`}</span>
      </div>
      <div className="status-age" data-testid="status-age">
        {newest ? formatAge(newest.age_seconds) : 'Noch keins'}
      </div>
      {newest ? (
        <p className="status-newest">
          Letztes Backup: <span className="name mono">{newest.name}</span> · {formatBytes(newest.size_bytes)}
        </p>
      ) : (
        <p className="status-newest">Sobald Home Assistant ein Backup schreibt, erscheint es hier.</p>
      )}
      <p className="status-msg">{health.message}</p>
      <p className="status-foot">
        Ampel: grün bis {formatHours(status.thresholds.warn_hours)} · gelb bis {formatHours(status.thresholds.error_hours)} · danach rot
      </p>
    </section>
  )
}

function StorageCard({ status }) {
  const storage = status.storage
  const barClass = storage.percent_used >= 90 ? 'error' : storage.percent_used >= 75 ? 'warn' : ''
  return (
    <section className="card" aria-labelledby="storage-title" data-testid="storage-card">
      <h2 className="card-title" id="storage-title">
        <Icon name="drive" size={17} /> Speicher
      </h2>
      {storage.exists ? (
        <>
          <div className="big-number">
            {formatPercent(storage.percent_used)} <span className="big-number-sub">belegt</span>
          </div>
          <div
            className="bar"
            role="progressbar"
            aria-valuemin="0"
            aria-valuemax="100"
            aria-valuenow={Math.round(storage.percent_used)}
            aria-label="Speicherbelegung"
          >
            <div className={`bar-fill ${barClass}`} style={{ width: `${Math.min(100, Math.max(0, storage.percent_used))}%` }} />
          </div>
          <div className="stat-row">
            <span>
              <strong>{formatBytes(storage.used_bytes)}</strong> belegt
            </span>
            <span>
              <strong>{formatBytes(storage.free_bytes)}</strong> frei
            </span>
          </div>
          <div className="mini-stats">
            <div className="mini">
              <div className="mini-label">Backups</div>
              <div className="mini-value">{status.backups.count}</div>
            </div>
            <div className="mini">
              <div className="mini-label">Backup-Größe</div>
              <div className="mini-value">{formatBytes(status.backups.total_bytes)}</div>
            </div>
          </div>
        </>
      ) : (
        <div className="empty-inline">
          Das Datenverzeichnis <code>{status.share.path}</code> ist nicht eingebunden. Bitte den Mount im Container prüfen.
        </div>
      )}
      <p className="card-note">Gesamt {formatBytes(storage.total_bytes)} · Wie viele Backups aufbewahrt werden, stellt Home Assistant ein.</p>
    </section>
  )
}

function ShareCard({ status }) {
  const active = status.samba.active
  return (
    <section className="card" aria-labelledby="share-title" data-testid="share-card">
      <h2 className="card-title" id="share-title">
        <Icon name="share" size={17} /> Samba-Freigabe
      </h2>
      <div className="share-list">
        <div className="share-row">
          <span className="share-label">Status</span>
          <span className="share-value">
            <span className={`dot ${active ? '' : 'off'}`} /> {active ? 'Samba läuft' : `Samba nicht aktiv (${status.samba.state})`}
          </span>
        </div>
        <div className="share-row">
          <span className="share-label">Server</span>
          <div className="share-value">
            <span className="mono">{status.server_ip || 'unbekannt'}</span>
            {status.server_ip && <CopyButton value={status.server_ip} label="IP" />}
          </div>
        </div>
        <div className="share-row">
          <span className="share-label">Freigabe</span>
          <div className="share-value">
            <span className="mono">{status.share.name}</span>
          </div>
        </div>
        <div className="share-row">
          <span className="share-label">Netzwerkpfad</span>
          <div className="share-value">
            <span className="mono">{status.share.unc}</span>
            <CopyButton value={status.share.unc} label="Pfad" />
          </div>
        </div>
        <div className="share-row">
          <span className="share-label">Benutzer</span>
          <div className="share-value">
            <span className="mono">{status.share.smb_user}</span>
          </div>
        </div>
      </div>
      <p className="card-note">
        Passwort: siehe Installer-Zusammenfassung oder <code>/root/ha-backup-credentials.txt</code> im Container.
      </p>
    </section>
  )
}

function BackupList({ status }) {
  const items = status.backups.items
  const count = status.backups.count
  return (
    <section className="section" aria-labelledby="backups-title" data-testid="backup-section">
      <div className="section-head">
        <div>
          <h2 id="backups-title">Backups auf dem Share</h2>
          <p className="section-sub">
            {count === 0 ? 'Noch keine Dateien' : `${count} ${count === 1 ? 'Datei' : 'Dateien'} · ${formatBytes(status.backups.total_bytes)} gesamt`}
          </p>
        </div>
      </div>
      <div className="card backup-card">
        {items.length === 0 ? (
          <div className="empty" data-testid="backup-empty">
            <div className="empty-icon">
              <Icon name="drive" size={28} />
            </div>
            <strong>Noch keine Backups</strong>
            Richte die Freigabe in Home Assistant als Backup-Ziel ein und starte ein Backup – dann erscheint die Datei hier.
          </div>
        ) : (
          <>
            <div className="backup-head" aria-hidden="true">
              <span>Datei</span>
              <span>Größe</span>
              <span>Datum</span>
              <span>Alter</span>
            </div>
            <ul className="backup-list" data-testid="backup-list">
              {items.map((item) => (
                <li className="backup-item" key={item.name}>
                  <span className="b-name" title={item.name}>
                    {item.name}
                  </span>
                  <span className="b-size">{formatBytes(item.size_bytes)}</span>
                  <span className="b-date">{formatDate(item.modified_at)}</span>
                  <span className="b-age">{formatAge(item.age_seconds)}</span>
                </li>
              ))}
            </ul>
            {count > items.length && (
              <p className="more-note">
                … und {count - items.length} weitere {count - items.length === 1 ? 'Datei' : 'Dateien'} (Anzeige auf {items.length} begrenzt).
              </p>
            )}
          </>
        )}
      </div>
    </section>
  )
}

function SetupGuide({ status }) {
  return (
    <section className="card guide-card" aria-labelledby="guide-title" data-testid="setup-guide">
      <h2 className="card-title" id="guide-title">
        <Icon name="server" size={17} /> In Home Assistant einbinden
      </h2>
      <ol className="guide-steps">
        <li className="guide-step">
          <span className="step-num">1</span>
          <div className="step-body">
            <p>
              In Home Assistant <strong>Einstellungen → System → Speicher</strong> öffnen und <strong>Speicher hinzufügen</strong> wählen.
            </p>
          </div>
        </li>
        <li className="guide-step">
          <span className="step-num">2</span>
          <div className="step-body">
            <p>
              Typ <strong>Samba/Windows (CIFS)</strong> wählen, Nutzung <strong>Backup</strong> und diese Werte eintragen:
            </p>
            <div className="chips">
              <span className="chip">
                Server <code className="mono">{status.server_ip || '<CT-IP>'}</code>
                {status.server_ip && <CopyButton value={status.server_ip} label="IP" />}
              </span>
              <span className="chip">
                Freigabe <code className="mono">{status.share.name}</code>
              </span>
              <span className="chip">
                Benutzer <code className="mono">{status.share.smb_user}</code>
              </span>
              <span className="chip">Protokoll: Auto (2.1+)</span>
            </div>
            <p className="step-hint">Passwort: das SMB-Passwort aus der Installer-Zusammenfassung (auch in <code>/root/ha-backup-credentials.txt</code>).</p>
          </div>
        </li>
        <li className="guide-step">
          <span className="step-num">3</span>
          <div className="step-body">
            <p>
              Unter <strong>Einstellungen → System → Backups → Backup-Einstellungen → Orte</strong> die neue Freigabe als Backup-Ziel aktivieren.
            </p>
          </div>
        </li>
        <li className="guide-step">
          <span className="step-num">4</span>
          <div className="step-body">
            <p>
              Automatisches Backup einrichten (z. B. täglich, 3 Backups behalten) und das <strong>Emergency Kit</strong> mit dem Schlüssel sicher
              aufbewahren.
            </p>
          </div>
        </li>
        <li className="guide-step">
          <span className="step-num">5</span>
          <div className="step-body">
            <p>
              Ein manuelles Backup starten – es erscheint nach kurzer Zeit in der Liste oben. Einmal einen Restore testen, damit das Backup im
              Ernstfall wirklich hilft.
            </p>
          </div>
        </li>
      </ol>
      <div className="notice">
        <Icon name="lock" size={18} />
        <span>
          Home Assistant legt Backups verschlüsselt ab. Ohne Emergency-Kit bzw. Passwort lassen sie sich nicht wiederherstellen – das Passwort
          gehört nicht auf denselben Server.
        </span>
      </div>
    </section>
  )
}

function Dashboard({ auth, status, offline, lastUpdated, loading, error, onRefresh, onLogout }) {
  return (
    <div className="app-shell">
      <TopBar onRefresh={() => onRefresh()} refreshing={loading} onLogout={onLogout} />
      <main className="container main-content">
        {offline && (
          <div className="banner warn" role="status" data-testid="offline-banner">
            <Icon name="wifiOff" size={18} />
            <span>
              Keine Verbindung zum Server – angezeigt wird der letzte bekannte Stand{lastUpdated ? ` von ${formatClock(lastUpdated)}` : ''}.
            </span>
          </div>
        )}
        {error && !offline && (
          <div className="banner error" role="alert">
            <Icon name="alert" size={18} />
            <span>{error}</span>
          </div>
        )}
        <div className="top-grid">
          <StatusCard status={status} />
          <StorageCard status={status} />
          <ShareCard status={status} />
        </div>
        <BackupList status={status} />
        <SetupGuide status={status} />
      </main>
      <footer className="footer">
        <div className="container footer-inner">
          <span>
            HA Backup Server v{status.version} · {status.hostname} · angemeldet als <strong>{auth.user}</strong>
          </span>
          <span className="footer-meta">
            Zuletzt aktualisiert: {formatClock(lastUpdated)}
            <a href={REPO_URL} target="_blank" rel="noopener noreferrer">
              Projekt auf GitHub <Icon name="external" size={13} />
            </a>
          </span>
        </div>
      </footer>
    </div>
  )
}

function LoadingScreen({ error, onRetry }) {
  return (
    <div className="app-shell">
      <div className="loading-wrap">
        {error ? (
          <div className="card loading-card" role="alert">
            <div className="empty-icon">
              <Icon name="alert" size={28} />
            </div>
            <strong>Server nicht erreichbar</strong>
            <p>{error}</p>
            <button type="button" className="btn btn-primary" onClick={onRetry}>
              <Icon name="refresh" size={17} /> Erneut versuchen
            </button>
          </div>
        ) : (
          <div className="loading-card" data-testid="loading">
            <div className="spinner" aria-hidden="true" />
            <p>Status wird geladen …</p>
          </div>
        )}
      </div>
    </div>
  )
}

export default function App() {
  const [auth, setAuth] = useState(() => readSession(AUTH_KEY))
  const [status, setStatus] = useState(null)
  const [offline, setOffline] = useState(false)
  const [loading, setLoading] = useState(false)
  const [initialLoading, setInitialLoading] = useState(() => Boolean(readSession(AUTH_KEY)))
  const [error, setError] = useState('')
  const [loginError, setLoginError] = useState('')
  const [lastUpdated, setLastUpdated] = useState(null)
  const authRef = useRef(auth)
  authRef.current = auth

  const load = useCallback(async (currentAuth, { silent = false } = {}) => {
    if (!currentAuth) return
    if (!silent) setLoading(true)
    try {
      const response = await fetch('/api/status', {
        headers: { Authorization: `Basic ${currentAuth.token}`, Accept: 'application/json' },
        cache: 'no-store',
      })
      if (response.status === 401) {
        writeSession(AUTH_KEY, null)
        writeSession(SNAPSHOT_KEY, null)
        setAuth(null)
        setStatus(null)
        setOffline(false)
        setLastUpdated(null)
        setLoginError('Sitzung abgelaufen – bitte erneut anmelden.')
        return
      }
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const data = await response.json()
      setStatus(data)
      setOffline(false)
      setError('')
      setLastUpdated(new Date())
      writeSession(SNAPSHOT_KEY, { status: data, savedAt: Date.now() })
    } catch {
      const snapshot = readSession(SNAPSHOT_KEY)
      if (snapshot && snapshot.status) {
        setStatus(snapshot.status)
        setOffline(true)
        setError('')
        setLastUpdated(new Date(snapshot.savedAt || Date.now()))
      } else {
        setError('Der Server ist nicht erreichbar. Läuft der Container und stimmt die Adresse?')
      }
    } finally {
      setLoading(false)
      setInitialLoading(false)
    }
  }, [])

  useEffect(() => {
    if (!auth) return undefined
    load(auth, { silent: true })
    const timer = setInterval(() => {
      if (!document.hidden) load(authRef.current, { silent: true })
    }, REFRESH_MS)
    const onOnline = () => load(authRef.current, { silent: true })
    window.addEventListener('online', onOnline)
    return () => {
      clearInterval(timer)
      window.removeEventListener('online', onOnline)
    }
  }, [auth, load])

  async function handleLogin(username, password) {
    setLoginError('')
    setLoading(true)
    const token = encodeBasic(username, password)
    try {
      const response = await fetch('/api/status', {
        headers: { Authorization: `Basic ${token}`, Accept: 'application/json' },
        cache: 'no-store',
      })
      if (response.status === 401) {
        setLoginError('Benutzername oder Passwort ist falsch.')
        return
      }
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const data = await response.json()
      const nextAuth = { user: username, token }
      writeSession(AUTH_KEY, nextAuth)
      writeSession(SNAPSHOT_KEY, { status: data, savedAt: Date.now() })
      setAuth(nextAuth)
      setStatus(data)
      setOffline(false)
      setError('')
      setLastUpdated(new Date())
      setInitialLoading(false)
    } catch {
      setLoginError('Server nicht erreichbar. Bitte Verbindung und Adresse prüfen.')
    } finally {
      setLoading(false)
    }
  }

  function handleLogout() {
    writeSession(AUTH_KEY, null)
    writeSession(SNAPSHOT_KEY, null)
    setAuth(null)
    setStatus(null)
    setOffline(false)
    setError('')
    setLastUpdated(null)
    setLoginError('')
  }

  if (!auth) {
    return <LoginScreen onSubmit={handleLogin} loading={loading} error={loginError} />
  }

  if (!status) {
    if (initialLoading || (loading && !error)) {
      return <LoadingScreen error="" onRetry={() => load(auth)} />
    }
    return <LoadingScreen error={error || 'Keine Daten erhalten.'} onRetry={() => load(auth)} />
  }

  return (
    <Dashboard
      auth={auth}
      status={status}
      offline={offline}
      lastUpdated={lastUpdated}
      loading={loading}
      error={error}
      onRefresh={() => load(auth, { silent: false })}
      onLogout={handleLogout}
    />
  )
}
