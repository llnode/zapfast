import { intl } from '@kit.LocalizationKit';

const clocks: Map<string, intl.DateTimeFormat> = new Map();
const dates: Map<string, intl.DateTimeFormat> = new Map();

export function messageClock(timestamp: number, locale: string): string {
  if (timestamp <= 0) {
    return '';
  }
  let format = clocks.get(locale);
  if (format === undefined) {
    format = new intl.DateTimeFormat(locale, { hour: 'numeric', minute: '2-digit' });
    clocks.set(locale, format);
  }
  return format.format(new Date(timestamp * 1000));
}

// Keep day grouping independent of the displayed language.
export function messageDay(timestamp: number): string {
  if (timestamp <= 0) {
    return '';
  }
  const date = new Date(timestamp * 1000);
  const today = new Date();
  const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1);
  if (date.toDateString() === today.toDateString()) {
    return '今天';
  }
  if (date.toDateString() === yesterday.toDateString()) {
    return '昨天';
  }
  return date.toDateString();
}

export function displayMessageDate(timestamp: number, locale: string): string {
  if (timestamp <= 0) {
    return '';
  }
  const date = new Date(timestamp * 1000);
  const includeYear = date.getFullYear() !== new Date().getFullYear();
  const key = locale + (includeYear ? '/year' : '');
  let format = dates.get(key);
  if (format === undefined) {
    format = new intl.DateTimeFormat(locale,
      { month: 'short', day: 'numeric', year: includeYear ? 'numeric' : undefined });
    dates.set(key, format);
  }
  return format.format(date);
}
