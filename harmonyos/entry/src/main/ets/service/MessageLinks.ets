import { url } from '@kit.ArkTS';

export class MessageLinkPart {
  readonly text: string;
  readonly target: string;
  readonly videoId: string;

  constructor(text: string, target: string = '', videoId: string = '') {
    this.text = text;
    this.target = target;
    this.videoId = videoId;
  }
}

const YOUTUBE_HOSTS: string[] = [
  'youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com',
  'youtube-nocookie.com', 'www.youtube-nocookie.com', 'youtu.be'
];
const VIDEO_ID = /^[A-Za-z0-9_-]{11}$/;

function trimLinkEnding(candidate: string): string {
  let link = candidate.replace(/[.,;!?，。；！？：、]+$/, '');
  while (link.endsWith(')') && link.split(')').length > link.split('(').length) {
    link = link.slice(0, -1);
  }
  return link;
}

function youtubeId(parsed: url.URL): string {
  if (parsed.username || parsed.password || parsed.port || !YOUTUBE_HOSTS.includes(parsed.hostname)) {
    return '';
  }
  const parts = parsed.pathname.split('/').filter((part: string): boolean => part.length > 0);
  let id = '';
  if (parsed.hostname === 'youtu.be' && parts.length === 1) {
    id = parts[0];
  } else if (parts.length === 1 && parts[0] === 'watch') {
    id = parsed.params.get('v') ?? '';
  } else if (parts.length === 2 && ['shorts', 'live', 'embed', 'v'].includes(parts[0])) {
    id = parts[1];
  }
  return VIDEO_ID.test(id) ? id : '';
}

export function messageLinkParts(text: string): MessageLinkPart[] {
  const pattern = /https?:\/\/[^\s<>"'`\[\]{}，。！？；：、]+|(?:www\.|m\.|music\.)?youtube\.com\/[^\s<>"'`\[\]{}，。！？；：、]+|youtu\.be\/[^\s<>"'`\[\]{}，。！？；：、]+/gi;
  const parts: MessageLinkPart[] = [];
  let offset = 0;
  let match = pattern.exec(text);
  while (match !== null) {
    const candidate = trimLinkEnding(match[0]);
    const explicit = /^https?:\/\//i.test(candidate);
    const prefix = match.index > 0 ? text[match.index - 1] : '';
    if (explicit || !/[A-Za-z0-9_.@/=-]/.test(prefix)) {
      try {
        const parsed = url.URL.parseURL(explicit ? candidate : 'https://' + candidate);
        if (parsed.hostname && !parsed.username && !parsed.password) {
          if (match.index > offset) {
            parts.push(new MessageLinkPart(text.slice(offset, match.index)));
          }
          parts.push(new MessageLinkPart(candidate, parsed.href, youtubeId(parsed)));
          offset = match.index + candidate.length;
        }
      } catch (_) {
        // Keep malformed URLs as literal text.
      }
    }
    match = pattern.exec(text);
  }
  if (offset < text.length) {
    parts.push(new MessageLinkPart(text.slice(offset)));
  }
  return parts;
}

export function youtubePreviews(text: string): MessageLinkPart[] {
  const ids = new Set<string>();
  return messageLinkParts(text).filter((part: MessageLinkPart): boolean => {
    if (!part.videoId || ids.has(part.videoId)) {
      return false;
    }
    ids.add(part.videoId);
    return true;
  });
}

export function youtubePlayback(part: MessageLinkPart): string {
  const parsed = url.URL.parseURL(part.target);
  const offset = parsed.params.get('t') ?? parsed.params.get('start') ?? '';
  const playback = 'https://www.youtube.com/watch?v=' + part.videoId;
  return /^\d{1,8}$|^(?:\d+h)?(?:\d+m)?(?:\d+s)?$/.test(offset) && offset
    ? playback + '&t=' + offset : playback;
}
