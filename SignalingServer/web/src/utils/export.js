// Spreadsheet tools may interpret device/user-provided text as formulas.
export function csvCell(value) {
  let text = String(value ?? '')
  if (typeof value === 'string' && (/^\s*[=+@-]/.test(text) || /^[\t\r\n]/.test(text))) text = "'" + text
  return /[,"\r\n]/.test(text) ? '"' + text.replaceAll('"', '""') + '"' : text
}

export function exportCSV(columns, data, filename = 'export.csv') {
  const header = columns.map(c => csvCell(c.label)).join(',')
  const rows = data.map(row => columns.map(c => csvCell(row[c.key])).join(','))
  const csv = [header, ...rows].join('\n')
  const BOM = '﻿'
  const blob = new Blob([BOM + csv], { type: 'text/csv;charset=utf-8;' })
  const url = URL.createObjectURL(blob)
  const link = document.createElement('a')
  link.href = url
  link.download = filename
  link.click()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}
