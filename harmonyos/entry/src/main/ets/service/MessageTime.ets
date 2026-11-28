function twoDigits(value: number): string {
  return value.toString().padStart(2, '0');
}

export function messageClock(timestamp: number): string {
  if (timestamp <= 0) {
    return '';
  }
  const date = new Date(timestamp * 1000);
  return twoDigits(date.getHours()) + ':' + twoDigits(date.getMinutes());
}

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
  const year = date.getFullYear() === today.getFullYear() ? '' : date.getFullYear().toString() + '年';
  return year + (date.getMonth() + 1).toString() + '月' + date.getDate().toString() + '日';
}

export function conversationTime(timestamp: number): string {
  const day = messageDay(timestamp);
  return day === '今天' ? messageClock(timestamp) : day;
}
