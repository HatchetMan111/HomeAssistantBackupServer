const numberFmt = new Intl.NumberFormat('de-DE', { maximumFractionDigits: 1 })
const dateFmt = new Intl.DateTimeFormat('de-DE', {
  day: '2-digit',
  month: '2-digit',
  year: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
})
const timeFmt = new Intl.DateTimeFormat('de-DE', {
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
})

export function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes < 0) return '–'
  if (bytes < 1024) return `${Math.round(bytes)} B`
  const units = ['KB', 'MB', 'GB', 'TB']
  let value = bytes
  let index = -1
  do {
    value /= 1024
    index += 1
  } while (value >= 1024 && index < units.length - 1)
  return `${numberFmt.format(value)} ${units[index]}`
}

export function formatAge(seconds) {
  if (seconds === null || seconds === undefined || !Number.isFinite(Number(seconds))) return '–'
  const total = Math.max(0, Math.floor(Number(seconds)))
  if (total < 10) return 'gerade eben'
  if (total < 60) return `vor ${total} Sek.`
  if (total < 3600) return `vor ${Math.round(total / 60)} Min.`
  if (total < 86400) {
    const hours = Math.floor(total / 3600)
    const minutes = Math.floor((total % 3600) / 60)
    return minutes > 0 ? `vor ${hours} Std. ${minutes} Min.` : `vor ${hours} Std.`
  }
  const days = Math.floor(total / 86400)
  const hours = Math.floor((total % 86400) / 3600)
  const dayLabel = days === 1 ? '1 Tag' : `${days} Tagen`
  return hours > 0 ? `vor ${dayLabel} ${hours} Std.` : `vor ${dayLabel}`
}

export function formatDate(iso) {
  if (!iso) return '–'
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return '–'
  return dateFmt.format(date)
}

export function formatClock(date) {
  if (!(date instanceof Date) || Number.isNaN(date.getTime())) return '–'
  return timeFmt.format(date)
}

export function formatPercent(value) {
  if (!Number.isFinite(Number(value))) return '–'
  return `${numberFmt.format(Number(value))} %`
}

export function formatHours(hours) {
  if (!Number.isFinite(Number(hours))) return '–'
  if (Number(hours) >= 48 && Number(hours) % 24 === 0) {
    const days = Number(hours) / 24
    return days === 1 ? '1 Tag' : `${days} Tage`
  }
  return `${numberFmt.format(Number(hours))} Std.`
}
