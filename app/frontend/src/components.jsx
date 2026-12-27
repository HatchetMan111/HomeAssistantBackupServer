import { useEffect, useRef, useState } from 'react'
import { Icon } from './icons'

const PASSWORD_CHARS = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789._@+=:,/-'

export function generatePassword(length = 16) {
  const values = new Uint32Array(length)
  crypto.getRandomValues(values)
  let out = ''
  for (let i = 0; i < length; i += 1) out += PASSWORD_CHARS[values[i] % PASSWORD_CHARS.length]
  return out
}

export async function copyText(value) {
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

export function CopyButton({ value, label = 'Kopieren', ariaLabel = '', testId = '' }) {
  const [copied, setCopied] = useState(false)
  const timer = useRef(null)
  useEffect(() => () => clearTimeout(timer.current), [])
  async function handleCopy() {
    if (!value) return
    const ok = await copyText(value)
    if (!ok) return
    setCopied(true)
    clearTimeout(timer.current)
    timer.current = setTimeout(() => setCopied(false), 1800)
  }
  return (
    <button
      type="button"
      className="copy-btn"
      onClick={handleCopy}
      disabled={!value}
      aria-label={ariaLabel || `${label}: ${value}`}
      data-testid={testId || undefined}
    >
      <Icon name={copied ? 'check' : 'copy'} size={14} />
      <span>{copied ? 'Kopiert' : label}</span>
    </button>
  )
}

export function Alert({ kind = 'info', children, testId = '' }) {
  const icon = kind === 'error' ? 'alert' : kind === 'success' ? 'checkCircle' : kind === 'warn' ? 'alert' : 'info'
  return (
    <div className={`alert alert-${kind}`} role={kind === 'error' ? 'alert' : 'status'} data-testid={testId || undefined}>
      <Icon name={icon} size={17} />
      <div className="alert-body">{children}</div>
    </div>
  )
}

export function TextField({ id, label, value, onChange, type = 'text', placeholder = '', hint = '', disabled = false, required = false, testId = '', inputMode, autoComplete = 'off', min, max, step }) {
  return (
    <div className="field">
      <label htmlFor={id}>{label}{required && <span className="req" aria-hidden="true"> *</span>}</label>
      <input
        id={id}
        type={type}
        value={value}
        onChange={(event) => onChange(event.target.value)}
        placeholder={placeholder}
        disabled={disabled}
        required={required}
        data-testid={testId || undefined}
        inputMode={inputMode}
        autoComplete={autoComplete}
        min={min}
        max={max}
        step={step}
        autoCapitalize="none"
        spellCheck="false"
      />
      {hint && <p className="field-hint">{hint}</p>}
    </div>
  )
}

export function PasswordField({ id, label, value, onChange, hint = '', disabled = false, required = false, testId = '', autoComplete = 'new-password', placeholder = '', showToggle = true }) {
  const [show, setShow] = useState(false)
  return (
    <div className="field">
      <label htmlFor={id}>{label}{required && <span className="req" aria-hidden="true"> *</span>}</label>
      <div className="password-wrap">
        <input
          id={id}
          type={show ? 'text' : 'password'}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          placeholder={placeholder}
          disabled={disabled}
          required={required}
          data-testid={testId || undefined}
          autoComplete={autoComplete}
          autoCapitalize="none"
          spellCheck="false"
        />
        {showToggle && (
          <button
            type="button"
            className="pw-toggle"
            onClick={() => setShow((current) => !current)}
            aria-label={show ? 'Passwort verbergen' : 'Passwort anzeigen'}
            aria-pressed={show}
            tabIndex={-1}
          >
            <Icon name={show ? 'eyeOff' : 'eye'} size={19} />
          </button>
        )}
      </div>
      {hint && <p className="field-hint">{hint}</p>}
    </div>
  )
}

export function PasswordGenerator({ value, onGenerate, onCopy, disabled = false, testId = '' }) {
  return (
    <div className="pw-actions">
      <button type="button" className="btn btn-soft" onClick={onGenerate} disabled={disabled} data-testid={testId || undefined}>
        <Icon name="refresh" size={15} /> Passwort generieren
      </button>
      <CopyButton value={value} label="Kopieren" ariaLabel="Passwort kopieren" testId={`${testId || 'pw'}-copy`} />
    </div>
  )
}
