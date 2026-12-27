import { useCallback, useEffect, useRef, useState } from 'react'
import { Icon } from './icons'
import { Overview } from './Overview'
import { SettingsView } from './Settings'
import { formatClock } from './lib/format'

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

async function requestWithAuth(currentAuth, path, { method = 'GET', body } = {}) {
  const headers = { Authorization: `Basic ${currentAuth.token}`, Accept: 'application/json' }
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json'
    headers['X-HABACKUP-ACTION'] = '1'
  }
  const response = await fetch(path, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
    cache: 'no-store',
  })
  let data = null
  try {
    data = await response.json()
  } catch {
    // Antwort ohne JSON-Body (z. B. 502)
  }
  return { response, data }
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
        <p className="login-sub">
          Melde dich an, um Speicher, Backups und Zugangsdaten deines Backup-Ziels zu sehen – und alles direkt im Browser einzustellen.
        </p>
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
            Zugangsdaten stehen in der Installer-Zusammenfassung oder unter <code>/root/ha-backup-credentials.txt</code> im Container. Nach dem
            Anmelden werden sie im Dashboard angezeigt und können dort geändert werden.
          </span>
        </p>
      </div>
    </div>
  )
}

function TopBar({ view, onNavigate, onRefresh, refreshing, onLogout }) {
  return (
    <header className="topbar">
      <div className="container topbar-inner">
        <Brand />
        <nav className="tabs" aria-label="Hauptnavigation">
          <button
            type="button"
            className={`tab ${view === 'overview' ? 'active' : ''}`}
            onClick={() => onNavigate('overview')}
            aria-current={view === 'overview' ? 'page' : undefined}
            data-testid="nav-overview"
          >
            <Icon name="home" size={17} />
            <span>Übersicht</span>
          </button>
          <button
            type="button"
            className={`tab ${view === 'settings' ? 'active' : ''}`}
            onClick={() => onNavigate('settings')}
            aria-current={view === 'settings' ? 'page' : undefined}
            data-testid="nav-settings"
          >
            <Icon name="sliders" size={17} />
            <span>Einstellungen</span>
          </button>
        </nav>
        <div className="topbar-actions">
          <button
            type="button"
            className="btn"
            onClick={onRefresh}
            disabled={refreshing}
            aria-label="Status aktualisieren"
            data-testid="refresh-button"
          >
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

function PortRestartOverlay({ port, restartIn }) {
  const [remaining, setRemaining] = useState(Math.max(1, Math.ceil(restartIn) + 2))
  const targetUrl = `${window.location.protocol}//${window.location.hostname}:${port}/`

  useEffect(() => {
    const timer = setInterval(() => {
      setRemaining((value) => (value <= 1 ? 0 : value - 1))
    }, 1000)
    return () => clearInterval(timer)
  }, [])

  useEffect(() => {
    if (remaining <= 0) window.location.assign(targetUrl)
  }, [remaining, targetUrl])

  return (
    <div className="overlay" role="alertdialog" aria-modal="true" aria-labelledby="port-overlay-title" data-testid="port-overlay">
      <div className="overlay-card">
        <div className="spinner" aria-hidden="true" />
        <h2 id="port-overlay-title">Dashboard wird umgestellt …</h2>
        <p>
          Der neue Port <strong className="mono">{port}</strong> ist gespeichert. Das Dashboard startet neu und ist gleich unter{' '}
          <code>{targetUrl}</code> erreichbar. Dort meldest du dich ggf. einmal neu an.
        </p>
        <p className="overlay-count" data-testid="port-overlay-count">
          {remaining > 0 ? `Weiterleitung in ${remaining} Sek.` : 'Weiterleitung …'}
        </p>
        <a className="btn btn-primary btn-inline" href={targetUrl}>
          Jetzt öffnen
        </a>
      </div>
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
            <button type="button" className="btn btn-primary btn-inline" onClick={onRetry}>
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
  const [settings, setSettings] = useState(null)
  const [settingsError, setSettingsError] = useState('')
  const [credentials, setCredentials] = useState(null)
  const [credsLoading, setCredsLoading] = useState(false)
  const [credsError, setCredsError] = useState('')
  const [view, setView] = useState('overview')
  const [portChange, setPortChange] = useState(null)
  const [offline, setOffline] = useState(false)
  const [loading, setLoading] = useState(false)
  const [initialLoading, setInitialLoading] = useState(() => Boolean(readSession(AUTH_KEY)))
  const [error, setError] = useState('')
  const [loginError, setLoginError] = useState('')
  const [lastUpdated, setLastUpdated] = useState(null)
  const authRef = useRef(auth)
  authRef.current = auth

  const expireSession = useCallback((message = 'Sitzung abgelaufen – bitte erneut anmelden.') => {
    writeSession(AUTH_KEY, null)
    writeSession(SNAPSHOT_KEY, null)
    authRef.current = null
    setAuth(null)
    setStatus(null)
    setSettings(null)
    setCredentials(null)
    setSettingsError('')
    setCredsError('')
    setView('overview')
    setPortChange(null)
    setOffline(false)
    setLastUpdated(null)
    setError('')
    setLoginError(message)
  }, [])

  const load = useCallback(
    async (currentAuth, { silent = false } = {}) => {
      if (!currentAuth) return
      if (!silent) setLoading(true)
      try {
        const { response, data } = await requestWithAuth(currentAuth, '/api/status')
        if (response.status === 401) {
          expireSession()
          return
        }
        if (!response.ok || !data) throw new Error(`HTTP ${response.status}`)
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
    },
    [expireSession]
  )

  const loadSettings = useCallback(
    async (currentAuth) => {
      if (!currentAuth) return
      try {
        const { response, data } = await requestWithAuth(currentAuth, '/api/settings')
        if (response.status === 401) {
          expireSession()
          return
        }
        if (!response.ok || !data?.settings) throw new Error(`HTTP ${response.status}`)
        setSettings(data.settings)
        setSettingsError('')
      } catch {
        setSettingsError('Einstellungen konnten nicht geladen werden. Bitte Verbindung prüfen und erneut versuchen.')
      }
    },
    [expireSession]
  )

  const loadCredentials = useCallback(
    async (currentAuth, { quiet = false } = {}) => {
      if (!currentAuth) return
      if (!quiet) setCredsLoading(true)
      try {
        const { response, data } = await requestWithAuth(currentAuth, '/api/credentials')
        if (response.status === 401) {
          expireSession()
          return
        }
        if (!response.ok || !data?.credentials) throw new Error(`HTTP ${response.status}`)
        setCredentials(data.credentials)
        setCredsError('')
      } catch (err) {
        if (err instanceof Error && err.message.startsWith('HTTP')) {
          setCredsError('Zugangsdaten konnten nicht geladen werden. Läuft der Einstellungsdienst habackup-ctl?')
        } else if (!quiet) {
          setCredsError('Zugangsdaten konnten nicht geladen werden – der Server ist nicht erreichbar.')
        }
      } finally {
        if (!quiet) setCredsLoading(false)
      }
    },
    [expireSession]
  )

  useEffect(() => {
    if (!auth) return undefined
    load(auth, { silent: true })
    loadSettings(auth)
    loadCredentials(auth)
    const timer = setInterval(() => {
      if (!document.hidden && !portChange) load(authRef.current, { silent: true })
    }, REFRESH_MS)
    const onOnline = () => {
      load(authRef.current, { silent: true })
      loadSettings(authRef.current)
    }
    window.addEventListener('online', onOnline)
    return () => {
      clearInterval(timer)
      window.removeEventListener('online', onOnline)
    }
  }, [auth, load, loadSettings, loadCredentials, portChange])

  async function action(path, method, body) {
    const currentAuth = authRef.current
    if (!currentAuth) throw new Error('Nicht angemeldet.')
    let result
    try {
      result = await requestWithAuth(currentAuth, path, { method, body })
    } catch {
      throw new Error('Server nicht erreichbar. Bitte Verbindung prüfen.')
    }
    const { response, data } = result
    if (response.status === 401) {
      expireSession()
      throw new Error('Sitzung abgelaufen – bitte erneut anmelden.')
    }
    if (!response.ok) {
      throw new Error((data && data.detail) || `Speichern fehlgeschlagen (HTTP ${response.status}).`)
    }
    return data || {}
  }

  async function handleSaveSamba(payload) {
    const data = await action('/api/settings/samba', 'PUT', payload)
    if (data.settings) setSettings(data.settings)
    await Promise.all([load(authRef.current, { silent: true }), loadCredentials(authRef.current, { quiet: true })])
    return data
  }

  async function handleSaveDashboard(payload) {
    const data = await action('/api/settings/dashboard', 'PUT', payload)
    const newUser = data.auth_user || payload.auth_user
    const newPassword = payload.new_password || payload.current_password
    const nextAuth = { user: newUser, token: encodeBasic(newUser, newPassword) }
    authRef.current = nextAuth
    writeSession(AUTH_KEY, nextAuth)
    setAuth(nextAuth)
    if (data.settings) setSettings(data.settings)
    setCredentials(null)
    await Promise.all([loadCredentials(nextAuth), load(nextAuth, { silent: true })])
    return data
  }

  async function handleSaveLimits(payload) {
    const data = await action('/api/settings/limits', 'PUT', payload)
    if (data.settings) setSettings(data.settings)
    await load(authRef.current, { silent: true })
    return data
  }

  async function handleSavePort(payload) {
    const data = await action('/api/settings/port', 'PUT', payload)
    if (data.settings) setSettings(data.settings)
    if (data.restart_scheduled) {
      setPortChange({ port: data.port, restartIn: Number(data.restart_in) || 3 })
    }
    return data
  }

  async function handleRefresh() {
    if (!authRef.current) return
    await Promise.all([
      load(authRef.current, { silent: false }),
      loadSettings(authRef.current),
      loadCredentials(authRef.current, { quiet: true }),
    ])
  }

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
      authRef.current = nextAuth
      setAuth(nextAuth)
      setStatus(data)
      setOffline(false)
      setError('')
      setSettings(null)
      setCredentials(null)
      setLastUpdated(new Date())
      setInitialLoading(false)
      setView('overview')
      loadSettings(nextAuth)
      loadCredentials(nextAuth)
    } catch {
      setLoginError('Server nicht erreichbar. Bitte Verbindung und Adresse prüfen.')
    } finally {
      setLoading(false)
    }
  }

  function handleLogout() {
    writeSession(AUTH_KEY, null)
    writeSession(SNAPSHOT_KEY, null)
    authRef.current = null
    setAuth(null)
    setStatus(null)
    setSettings(null)
    setCredentials(null)
    setSettingsError('')
    setCredsError('')
    setView('overview')
    setPortChange(null)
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
    <div className="app-shell">
      <TopBar view={view} onNavigate={setView} onRefresh={handleRefresh} refreshing={loading} onLogout={handleLogout} />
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
        {view === 'settings' ? (
          <SettingsView
            settings={settings}
            loadError={settingsError}
            onReload={() => loadSettings(authRef.current)}
            onSaveSamba={handleSaveSamba}
            onSaveDashboard={handleSaveDashboard}
            onSaveLimits={handleSaveLimits}
            onSavePort={handleSavePort}
          />
        ) : (
          <Overview
            status={status}
            credentials={credentials}
            credsLoading={credsLoading}
            credsError={credsError}
            onReloadCreds={() => loadCredentials(authRef.current)}
            onOpenSettings={() => setView('settings')}
          />
        )}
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
      {portChange && <PortRestartOverlay port={portChange.port} restartIn={portChange.restartIn} />}
    </div>
  )
}
