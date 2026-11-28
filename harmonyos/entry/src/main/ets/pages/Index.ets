import { common } from '@kit.AbilityKit';
import native from 'libwhatsaqq.so';
import { loadSessionKey } from '../service/SessionKey';

const PAPER = '#F3F6F4';
const WHITE = '#FFFFFF';
const INK = '#183C47';
const MUTED = '#4C6570';
const MINT = '#BCF1C7';

interface ChatMessage {
  id: string;
  chat: string;
  sender: string;
  author: string;
  text: string;
  outgoing: boolean;
  timestamp: number;
}

interface RecentChat {
  id: string;
  title: string;
  timestamp: number;
}

interface Snapshot {
  revision: number;
  status: string;
  qr: string;
  code: string;
  expiresAt: number;
  pairingError: boolean;
  sending: boolean;
  sendFailed: boolean;
  messages: ChatMessage[];
  chats: RecentChat[];
}

interface ChatRow {
  id: string;
  title: string;
  preview: string;
  latestId: string;
  timestamp: number;
}

@Entry
@Component
struct Index {
  @State private status: string = 'idle';
  @State private qr: string = '';
  @State private code: string = '';
  @State private pairingError: boolean = false;
  @State private starting: boolean = false;
  @State private feedback: string = '';
  @State private phone: string = '';
  @State private selected: string = '';
  @State private title: string = '';
  @State private messages: ChatMessage[] = [];
  @State private chats: ChatRow[] = [];
  @State private draft: string = '';
  @State private sending: boolean = false;
  private revision: number = 0;
  private expiresAt: number = 0;
  private timer: number = -1;
  private lastSentChat: string = '';
  private lastSentDraft: string = '';
  private readonly drafts: Map<string, string> = new Map();
  private readonly scroller: Scroller = new Scroller();

  onPageShow(): void {
    if (!native || typeof native.snapshot !== 'function') {
      this.status = 'native_error';
      this.feedback = '无法加载消息核心。';
      return;
    }
    if (this.timer < 0) {
      this.refresh();
      this.timer = setInterval(() => this.refresh(), 500);
    }
  }

  onPageHide(): void {
    this.stopPolling();
  }

  aboutToDisappear(): void {
    this.stopPolling();
  }

  onBackPress(): boolean {
    if (this.selected.length === 0) {
      return false;
    }
    this.closeChat();
    return true;
  }

  private stopPolling(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private refresh(): void {
    const payload = native.snapshot(this.revision);
    if (payload.length === 0) {
      if (this.expiresAt > 0 && this.expiresAt * 1000 <= Date.now()) {
        this.code = '';
      }
      return;
    }
    const snapshot = JSON.parse(payload) as Snapshot;
    this.revision = snapshot.revision;
    this.status = snapshot.status;
    this.qr = snapshot.qr;
    this.expiresAt = snapshot.expiresAt;
    this.code = this.expiresAt * 1000 > Date.now() ? snapshot.code : '';
    this.pairingError = snapshot.pairingError;

    if (this.sending && !snapshot.sending) {
      if (this.selected === this.lastSentChat) {
        this.feedback = snapshot.sendFailed ? '发送未确认，请核对会话后再试。' : '';
        if (!snapshot.sendFailed && this.draft === this.lastSentDraft) {
          this.draft = '';
        }
      }
      if (!snapshot.sendFailed && this.drafts.get(this.lastSentChat) === this.lastSentDraft) {
        this.drafts.delete(this.lastSentChat);
      }
      this.lastSentChat = '';
      this.lastSentDraft = '';
    }
    this.sending = snapshot.sending;
    if (this.status === 'unlinked') {
      this.selected = '';
      this.draft = '';
      this.drafts.clear();
    }
    this.updateMessages(snapshot.messages, snapshot.chats);
  }

  private chatTitle(id: string): string {
    const fallback = id.split('@')[0];
    return id.endsWith('@g.us') ? '群聊 · ' + fallback.slice(-6) : fallback;
  }

  private updateMessages(all: ChatMessage[], recent: RecentChat[]): void {
    const rows: Map<string, ChatRow> = new Map();
    for (const chat of recent) {
      rows.set(chat.id, {
        id: chat.id,
        title: chat.title || this.chatTitle(chat.id),
        preview: '暂无可显示的文本',
        latestId: '',
        timestamp: chat.timestamp
      });
    }
    for (let index = all.length - 1; index >= 0; index--) {
      const message = all[index];
      const row = rows.get(message.chat);
      if (row !== undefined && row.latestId.length > 0) {
        continue;
      }
      rows.set(message.chat, {
        id: message.chat,
        title: row?.title ?? this.chatTitle(message.chat),
        preview: message.text,
        latestId: message.id,
        timestamp: Math.max(row?.timestamp ?? 0, message.timestamp)
      });
    }
    this.chats = Array.from(rows.values())
      .sort((first: ChatRow, second: ChatRow): number => second.timestamp - first.timestamp);
    const next = all.filter((message: ChatMessage): boolean => message.chat === this.selected)
      .sort((first: ChatMessage, second: ChatMessage): number => first.timestamp - second.timestamp);
    const previousLast = this.messages[this.messages.length - 1]?.id;
    this.messages = next;
    if (next.length > 0 && previousLast !== next[next.length - 1].id) {
      this.scroller.scrollEdge(Edge.Bottom);
    }
  }

  private async connect(): Promise<void> {
    const number = this.phone.trim().replace(/[+ ()-]/g, '');
    if (number.length > 0 && !/^[0-9]{7,15}$/.test(number)) {
      this.feedback = '请输入带国家或地区码的手机号。';
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.starting = true;
    this.feedback = '';
    try {
      const key = await loadSessionKey(context.filesDir);
      try {
        if (!native.start(context.filesDir, key, number)) {
          this.feedback = '无法启动连接，请重试。';
        } else {
          this.phone = '';
          this.refresh();
        }
      } finally {
        key.fill(0);
      }
    } catch (_) {
      this.feedback = '无法读取或创建安全会话，请检查设备解锁状态。';
    } finally {
      this.starting = false;
    }
  }

  private openChat(chat: ChatRow): void {
    this.selected = chat.id;
    this.title = chat.title;
    this.messages = [];
    this.draft = this.drafts.get(chat.id) ?? '';
    this.feedback = '';
    this.revision = 0;
    this.refresh();
  }

  private closeChat(): void {
    this.drafts.set(this.selected, this.draft);
    this.selected = '';
    this.messages = [];
    this.feedback = '';
  }

  private send(): void {
    if (this.sending) {
      return;
    }
    if (!native.send(this.selected, this.draft)) {
      this.feedback = '当前无法发送，请检查连接。';
      return;
    }
    this.lastSentChat = this.selected;
    this.lastSentDraft = this.draft;
    this.feedback = '';
    this.sending = true;
  }

  private connectionLabel(): string {
    switch (this.status) {
      case 'online': return '已连接';
      case 'pairing': return '等待关联';
      case 'connecting': return '连接中';
      case 'reconnecting': return '正在重连';
      case 'unlinked': return '关联已失效';
      case 'native_error': return '消息核心不可用';
      case 'storage_error': return '无法打开加密会话';
      case 'connection_error': return '连接启动失败';
      case 'stopping': return '正在结束连接';
      case 'stopped': return '连接已结束';
      default: return '尚未连接';
    }
  }

  private canConnect(): boolean {
    return this.status === 'idle' || this.status === 'storage_error' ||
      this.status === 'connection_error' || this.status === 'stopped' || this.status === 'unlinked';
  }

  @Builder
  private header() {
    Row({ space: 12 }) {
      if (this.selected.length > 0) {
        Button('返回', { type: ButtonType.Normal })
          .backgroundColor(INK)
          .fontColor(MINT)
          .onClick(() => this.closeChat());
      }
      Column({ space: 4 }) {
        Text(this.selected.length > 0 ? this.title : 'WhatsAqq')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(WHITE)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.connectionLabel()).fontSize(13).fontColor(MINT);
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
    }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: 12 }).backgroundColor(INK);
  }

  @Builder
  private pairing() {
    Scroll() {
      Column({ space: 16 }) {
        Text('关联设备').fontSize(30).fontWeight(FontWeight.Bold).fontColor(INK);
        Text('在主设备打开 WhatsApp → 已关联设备 → 关联设备。')
          .fontSize(16).fontColor(MUTED).textAlign(TextAlign.Center);
        if (this.qr.length > 0) {
          QRCode(this.qr).width(230).height(230).color(INK).backgroundColor(WHITE);
          Text('用主设备扫描此二维码').fontSize(14).fontColor(MUTED);
        }
        if (this.code.length > 0) {
          Text(this.code).fontSize(30).fontWeight(FontWeight.Bold).fontColor(INK);
          Text('在主设备选择使用手机号关联，然后输入配对码。')
            .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center);
        }
        if (this.pairingError) {
          Text('配对码不可用，可以继续扫码。').fontColor(MUTED);
        }
        if (this.canConnect()) {
          TextInput({ placeholder: '手机号含国际区号（可选）', text: this.phone })
            .type(InputType.PhoneNumber)
            .maxLength(24)
            .onChange((value: string) => this.phone = value)
            .width('100%').backgroundColor(PAPER);
          Button(this.starting ? '正在打开安全会话' : '连接 WhatsApp')
            .enabled(!this.starting)
            .backgroundColor(INK).fontColor(WHITE).width('100%')
            .onClick(() => { void this.connect(); });
          Text('非官方关联客户端。请使用测试账号验证。').fontSize(13).fontColor(MUTED);
        }
        if (!this.canConnect() && this.status !== 'stopping') {
          Button('结束本次关联')
            .backgroundColor(PAPER).fontColor(INK)
            .onClick(() => {
              if (native.stop()) {
                this.refresh();
              }
            });
        }
        if (this.feedback.length > 0) {
          Text(this.feedback).fontSize(14).fontColor('#855324').textAlign(TextAlign.Center);
        }
      }.width('100%').padding(20).margin({ top: 20, bottom: 20 }).borderRadius(22).backgroundColor(WHITE);
    }.scrollBar(BarState.Off).layoutWeight(1).width('100%').padding({ left: 16, right: 16 });
  }

  @Builder
  private conversationList() {
    if (this.chats.length === 0) {
      Column({ space: 8 }) {
        Text('暂无会话').fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
        Text('近期会话和新消息将在同步后显示。').fontSize(15).fontColor(MUTED);
      }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
    } else {
      List({ space: 2 }) {
        ForEach(this.chats, (chat: ChatRow) => {
          ListItem() {
            Column({ space: 6 }) {
              Text(chat.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1);
              Text(chat.preview).fontSize(14).fontColor(MUTED).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }.alignItems(HorizontalAlign.Start).width('100%').padding(16).backgroundColor(WHITE)
              .borderRadius(12).onClick(() => this.openChat(chat));
          }
        }, (chat: ChatRow): string => JSON.stringify([chat.id, chat.latestId, chat.title]));
      }.layoutWeight(1).width('100%').padding(12);
    }
  }

  @Builder
  private chat() {
    List({ space: 8, scroller: this.scroller }) {
      ForEach(this.messages, (message: ChatMessage) => {
        ListItem() {
          Row() {
            Column({ space: 4 }) {
              if (!message.outgoing && message.chat.endsWith('@g.us') && message.sender.length > 0) {
                Text(message.sender).fontSize(12).fontColor(MUTED);
              }
              Text(message.text).fontSize(16).fontColor(INK).copyOption(CopyOptions.LocalDevice);
            }.alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: '82%' })
              .padding({ top: 9, left: 12, right: 12, bottom: 9 })
              .backgroundColor(message.outgoing ? MINT : WHITE).borderRadius(14);
          }.width('100%').justifyContent(message.outgoing ? FlexAlign.End : FlexAlign.Start);
        }
      }, (message: ChatMessage): string => JSON.stringify([message.id, message.outgoing, message.author]));
    }.layoutWeight(1).width('100%').padding(12);
    if (this.feedback.length > 0) {
      Text(this.feedback).fontSize(13).fontColor('#855324').padding(6);
    }
    Row({ space: 8 }) {
      TextArea({ placeholder: '输入消息', text: this.draft })
        .layoutWeight(1)
        .constraintSize({ minHeight: 46, maxHeight: 128 })
        .maxLength(4000)
        .backgroundColor(PAPER)
        .onChange((value: string) => this.draft = value);
      Button(this.sending ? '发送中' : '发送')
        .backgroundColor(INK).fontColor(WHITE)
        .enabled(this.status === 'online' && !this.sending && this.draft.trim().length > 0)
        .onClick(() => this.send());
    }.width('100%').padding(10).backgroundColor(WHITE);
  }

  build() {
    Column() {
      this.header();
      if (this.selected.length > 0) {
        this.chat();
      } else if (this.status === 'online' || (this.status === 'reconnecting' && this.chats.length > 0)) {
        this.conversationList();
      } else {
        this.pairing();
      }
    }.width('100%').height('100%').backgroundColor(PAPER);
  }
}
