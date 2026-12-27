import { useEffect, useState } from 'react'
import { Icon } from './icons'
import { Alert, CopyButton } from './components'
import { formatAge, formatBytes, formatDate, formatHours, formatPercent } from './lib/format'

function CredentialRow({ label, value, copyLabel, copyAria, testId }) {
  return (
    <div className="cred-row">
      <span className="cred-label">{label}</span>
      <div className="cred-value">
        <code className="mono" data-testid={testId || undefined}>
          {value || '–'}
        </code>
        {value && <CopyButton value={value} label={copyLabel} ariaLabel={copyAria || `${label} kopieren`} />}
      </div>
    </div>
  )
}

function SecretRow({ label, value, revealed, onToggle, testId }) {
  return (
    <div className="cred-row">
      <span className="cred-label">{label}</span>
      <div className="cred-value">
        <code className="mono secret-text" data-testid={testId || undefined}>
          {value ? (revealed ? value : '••••••••••••') : '–'}
        </code>
        {value && (
          <>
            <button
              type="button"
              className="copy-btn"
              onClick={onToggle}
              aria-label={revealed ? `${label} verbergen` : `${label} anzeigen`}
              aria-pressed={revealed}
              data-testid={`toggle-${testId || 'secret'}`}
            >
              <Icon name={revealed ? 'eyeOff' : 'eye'} size={14} />
              <span>{revealed ? 'Verbergen' : 'Anzeigen'}</span>
            </button>
            <CopyButton value={value} label="Kopieren" ariaLabel={`${label} kopieren`} testId={`copy-${testId || 'secret'}`} />
          </>
        )}
      </div>
    </div>
  )
}

export function CredentialsCard({ credentials, credsLoading, credsError, onReload, onOpenSettings }) {
  const [showDash, setShowDash] = useState(false)
  const [showSmb, setShowSmb] = useState(false)
  const creds = credentials

  useEffect(() => {
    setShowDash(false)
  }, [creds?.dashboard_password])
  useEffect(() => {
    setShowSmb(false)
  }, [creds?.smb_password])

  return (
    <section className="card cred-card" aria-labelledby="credentials-title" data-testid="credentials-card">
      <div className="card-head">
        <div>
          <h2 className="card-title" id="credentials-title">
            <Icon name="key" size={17} /> Zugangsdaten
          </h2>
          <p className="card-sub">Zum Anmelden am Dashboard und für Home Assistant – hier sichtbar und mit einem Klick kopierbar.</p>
        </div>
        <button type="button" className="btn btn-soft" onClick={onOpenSettings} data-testid="credentials-to-settings">
          <Icon name="sliders" size={15} /> Ändern
        </button>
      </div>

      {credsLoading && !creds && (
        <div className="inline-loading" role="status">
          <span className="spinner spinner-sm" aria-hidden="true" /> Zugangsdaten werden geladen …
        </div>
      )}
      {!credsLoading && credsError && !creds && (
        <Alert kind="error" testId="credentials-error">
          <span>{credsError}</span>
          <button type="button" className="btn btn-soft" onClick={onReload}>
            <Icon name="refresh" size={15} /> Erneut laden
          </button>
        </Alert>
      )}
      {creds && (
        <div className="cred-grid">
          <div className="cred-block">
            <h3 className="cred-title">
              <Icon name="lock" size={15} /> Dashboard
            </h3>
            <CredentialRow
              label="Adresse"
              value={creds.dashboard_url}
              copyLabel="URL"
              copyAria="Dashboard-Adresse kopieren"
              testId="cred-dashboard-url"
            />
            <CredentialRow
              label="Benutzer"
              value={creds.dashboard_user}
              copyLabel="Kopieren"
              copyAria="Dashboard-Benutzer kopieren"
              testId="cred-dashboard-user"
            />
            <SecretRow
              label="Passwort"
              value={creds.dashboard_password}
              revealed={showDash}
              onToggle={() => setShowDash((value) => !value)}
              testId="dashboard-password"
            />
          </div>
          <div className="cred-block">
            <h3 className="cred-title">
              <Icon name="share" size={15} /> Samba / Home Assistant
            </h3>
            <CredentialRow
              label="Server"
              value={creds.smb_server}
              copyLabel="IP"
              copyAria="Samba-Server-IP kopieren"
              testId="cred-smb-server"
            />
            <CredentialRow
              label="Freigabe"
              value={creds.smb_share}
              copyLabel="Kopieren"
              copyAria="Samba-Freigabe kopieren"
              testId="cred-smb-share"
            />
            <CredentialRow
              label="Benutzer"
              value={creds.smb_user}
              copyLabel="Kopieren"
              copyAria="SMB-Benutzer kopieren"
              testId="cred-smb-user"
            />
            <SecretRow
              label="Passwort"
              value={creds.smb_password}
              revealed={showSmb}
              onToggle={() => setShowSmb((value) => !value)}
              testId="smb-password"
            />
          </div>
        </div>
      )}
      <p className="card-note">
        Änderungen an Freigabe, Benutzer oder Passwörtern wirken sofort. Home Assistant nutzt den SMB-Benutzer und das SMB-Passwort als
        Netzwerkspeicher – nach einer Änderung dort bitte aktualisieren.
      </p>
    </section>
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
        <span className="status-count">
          {status.backups.count === 1 ? '1 Backup auf dem Share' : `${status.backups.count} Backups auf dem Share`}
        </span>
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

function ShareCard({ status, onOpenSettings }) {
  const active = status.samba.active
  return (
    <section className="card" aria-labelledby="share-title" data-testid="share-card">
      <div className="card-head card-head-tight">
        <h2 className="card-title" id="share-title">
          <Icon name="share" size={17} /> Samba-Freigabe
        </h2>
        <button type="button" className="link-btn" onClick={onOpenSettings}>
          Bearbeiten
        </button>
      </div>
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
            {status.server_ip && <CopyButton value={status.server_ip} label="IP" ariaLabel="Server-IP kopieren" />}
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
            <CopyButton value={status.share.unc} label="Pfad" ariaLabel="Netzwerkpfad kopieren" />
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
        Passwort und weitere Zugangsdaten stehen in der <strong>Zugangsdaten</strong>-Karte. Freigabe, Benutzer und erlaubte HA-IPs lassen
        sich unter <button type="button" className="link-btn" onClick={onOpenSettings}>Einstellungen</button> ändern.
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
            {count === 0
              ? 'Noch keine Dateien'
              : `${count} ${count === 1 ? 'Datei' : 'Dateien'} · ${formatBytes(status.backups.total_bytes)} gesamt`}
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

function SetupGuide({ status, credentials }) {
  const smbPassword = credentials?.smb_password || ''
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
                {status.server_ip && <CopyButton value={status.server_ip} label="IP" ariaLabel="Server-IP kopieren" />}
              </span>
              <span className="chip">
                Freigabe <code className="mono">{status.share.name}</code>
              </span>
              <span className="chip">
                Benutzer <code className="mono">{status.share.smb_user}</code>
                <CopyButton value={status.share.smb_user} label="Kopieren" ariaLabel="SMB-Benutzer kopieren" />
              </span>
              <span className="chip">
                Passwort
                {smbPassword ? (
                  <CopyButton value={smbPassword} label="Kopieren" ariaLabel="SMB-Passwort kopieren" />
                ) : (
                  <span className="chip-hint">siehe Zugangsdaten-Karte</span>
                )}
              </span>
              <span className="chip">Protokoll: Auto (2.1+)</span>
            </div>
            <p className="step-hint">
              Das SMB-Passwort steht in der <strong>Zugangsdaten</strong>-Karte oben (Anzeigen/Kopieren) und in der Installer-Zusammenfassung.
            </p>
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

export function Overview({ status, credentials, credsLoading, credsError, onReloadCreds, onOpenSettings }) {
  return (
    <>
      <div className="top-grid">
        <StatusCard status={status} />
        <StorageCard status={status} />
        <ShareCard status={status} onOpenSettings={onOpenSettings} />
      </div>
      <CredentialsCard
        credentials={credentials}
        credsLoading={credsLoading}
        credsError={credsError}
        onReload={onReloadCreds}
        onOpenSettings={onOpenSettings}
      />
      <BackupList status={status} />
      <SetupGuide status={status} credentials={credentials} />
    </>
  )
}
