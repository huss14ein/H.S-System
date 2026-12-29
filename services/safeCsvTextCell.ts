/** Quote source-controlled text as one CSV cell and neutralize spreadsheet formula syntax. */
export function safeCsvTextCell(value: string | null | undefined): string {
  const text = String(value ?? '');
  const escaped = (/^[\s]*[=+@-]/.test(text) || /^[\t\r\n]/.test(text)) ? "'" + text : text;
  return /[,"\r\n]/.test(escaped) ? `"${escaped.replace(/"/g, '""')}"` : escaped;
}
