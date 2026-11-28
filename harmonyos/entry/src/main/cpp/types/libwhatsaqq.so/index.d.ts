export function start(directory: string, key: Uint8Array, phone: string): boolean;
export function stop(): boolean;
export function snapshot(revision: number): string;
export function send(chat: string, text: string): boolean;
export function loadChat(chat: string, older: boolean): boolean;
export function loadAvatar(target: string): boolean;
export function groupInfo(chat: string): boolean;
