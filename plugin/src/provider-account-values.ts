/** Strict value checks and formatters shared by the provider account adapters. */
import { ProviderAccountFailure } from './provider-account-types.ts'

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export function has(value: Record<string, unknown>, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(value, key)
}

export function optional<K extends string, V>(key: K, value: V | undefined): { [P in K]?: V } {
  return (value === undefined ? {} : { [key]: value }) as { [P in K]?: V }
}

export function text(value: unknown, limit: number): string | undefined {
  if (typeof value !== 'string') return undefined
  const trimmed = value.trim()
  return trimmed.length > 0 && trimmed.length <= limit ? trimmed : undefined
}

export function nonNegativeNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : undefined
}

export function nonNegativeInteger(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

export function decimalString(value: unknown): string | undefined {
  if (typeof value !== 'string' || value.length === 0 || value.length > 64) return undefined
  return /^\d+(?:\.\d+)?$/.test(value) ? value : undefined
}

/** Preserve the JSON number's decimal digits as a plain decimal string, never exponent notation. */
export function formatAmount(value: number): string {
  const textValue = String(value)
  return /[eE]/.test(textValue) ? expandExponent(textValue) : textValue
}

function expandExponent(value: string): string {
  const match = /^(\d+)(?:\.(\d+))?[eE]([+-]?\d+)$/.exec(value)
  if (match === null) return value
  const whole = match[1] ?? '0'
  const fraction = match[2] ?? ''
  const exponent = Number(match[3] ?? '0')
  const digits = whole + fraction
  const point = whole.length + exponent
  if (point <= 0) return `0.${'0'.repeat(-point)}${digits}`
  if (point >= digits.length) return `${digits}${'0'.repeat(point - digits.length)}`
  return `${digits.slice(0, point)}.${digits.slice(point)}`
}

const ISO_TIMESTAMP = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|([+-])(\d{2}):(\d{2}))$/

/** Strict ISO-8601 timestamp validation; invalid calendar dates are rejected too. */
export function timestamp(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined
  const textValue = value.trim()
  if (textValue.length === 0 || textValue.length > 64) return undefined
  const match = ISO_TIMESTAMP.exec(textValue)
  if (match === null) return undefined
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const hour = Number(match[4])
  const minute = Number(match[5])
  const second = Number(match[6])
  if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month)) return undefined
  if (hour > 23 || minute > 59 || second > 59) return undefined
  if (match[8] !== 'Z') {
    if (Number(match[10]) > 23 || Number(match[11]) > 59) return undefined
  }
  return Number.isFinite(Date.parse(textValue)) ? textValue : undefined
}

function daysInMonth(year: number, month: number): number {
  if (month === 2) return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28
  return month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31
}

export function malformed(): ProviderAccountFailure {
  return new ProviderAccountFailure('malformed')
}
