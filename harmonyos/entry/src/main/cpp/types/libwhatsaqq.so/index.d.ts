export function start(directory: string, key: Uint8Array, phone: string): boolean;
export function stop(): boolean;
export function snapshot(revision: number): string;
export function send(chat: string, text: string): boolean;
export function loadChat(chat: string, older: boolean): boolean;
export function loadAvatar(target: string): boolean;
export function groupInfo(chat: string): boolean;
export function shellAction(kind: string, value: string): boolean;
export function sendPhoto(chat: string, caption: string, image: Uint8Array, reply: string): boolean;
export function sendReply(chat: string, text: string, reply: string): boolean;
export function sendAttachment(chat: string, payload: string, bytes: Uint8Array): boolean;

export function notifications(reading: string): string;
