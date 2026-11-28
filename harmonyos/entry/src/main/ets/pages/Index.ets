import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import native from 'libwhatsaqq.so';
import { loadSessionKey } from '../service/SessionKey';
import { conversationTime, messageClock, messageDay } from '../service/MessageTime';

const PAPER = '#F1F4F1';
const FLOATING_TABS_API = 26;
const HISTORY_LOOKAHEAD = 12;
const WHITE = '#FFFFFF';
const INK = '#183C47';
const MUTED = '#4C6570';
const MINT = '#BCF1C7';
const LINE = '#DCE5E2';
const AVATAR_BG = '#D4E9E3';
const READ_TICK = '#176DC2';

class PhoneTabMaterial implements AttributeModifier<TabsAttribute> {
  applyNormalAttribute(tabs: TabsAttribute): void {
    if (deviceInfo.sdkApiVersion >= FLOATING_TABS_API) {
      // ArkUI enables its immersive material when the native floating style is active.
      tabs.barOverlap(true).barFloatingStyle({
        barSideMargin: 18,
        barBottomMargin: 10,
        maskHeight: 78,
        maskColor: '#00F1F4F1'
      });
    } else {
      tabs.barBackgroundColor(WHITE).divider({ strokeWidth: 1, color: LINE });
    }
  }
}

interface ChatMessage {
  id: string;
  chat: string;
  sender: string;
  author: string;
  text: string;
  quote: string;
  outgoing: boolean;
  timestamp: number;
  delivery: number;
  groupDelivered: number;
  groupRead: number;
}

interface MessageRow {
  message: ChatMessage;
  day: string;
}

class ChatMessages implements IDataSource {
  private items: ChatMessage[] = [];
  private readonly listeners: Set<DataChangeListener> = new Set();

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): MessageRow {
    const message = this.items[index];
    const day = messageDay(message.timestamp);
    return {
      message: message,
      day: index === 0 || day !== messageDay(this.items[index - 1].timestamp) ? day : ''
    };
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.add(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners.delete(listener);
  }

  lastKey(): string {
    return this.key(this.items[this.items.length - 1]);
  }

  private key(message: ChatMessage | undefined): string {
    return message ? JSON.stringify([message.id, message.outgoing, message.author]) : '';
  }

  replace(next: ChatMessage[]): void {
    const previous = this.items;
    this.items = next;
    const operations: DataOperation[] = [];
    let oldIndex = 0;
    let added = 0;
    for (let index = 0; index < next.length; index++) {
      if (oldIndex < previous.length && this.key(previous[oldIndex]) === this.key(next[index])) {
        if (added > 0) {
          operations.push({ type: DataOperationType.ADD, index: index - added, count: added });
          added = 0;
        }
        if (previous[oldIndex].delivery !== next[index].delivery || previous[oldIndex].sender !== next[index].sender ||
          previous[oldIndex].groupDelivered !== next[index].groupDelivered || previous[oldIndex].groupRead !== next[index].groupRead) {
          operations.push({ type: DataOperationType.CHANGE, index: index });
        }
        oldIndex++;
      } else {
        added++;
      }
    }
    if (oldIndex !== previous.length) {
      operations.splice(0, operations.length, { type: DataOperationType.RELOAD });
    } else if (added > 0) {
      operations.push({ type: DataOperationType.ADD, index: next.length - added, count: added });
    }
    if (operations.length > 0) {
      this.listeners.forEach((listener: DataChangeListener): void => listener.onDatasetChange(operations));
    }
  }
}

interface RecentChat {
  id: string;
  title: string;
  timestamp: number;
  preview: string;
  archived: number;
}

interface Avatar {
  id: string;
  url: string;
}

interface GroupMember {
  id: string;
  name: string;
  admin: boolean;
}

interface GroupInfo {
  id: string;
  subject: string;
  description: string;
  total: number;
  members: GroupMember[];
  current: boolean;
  from_messages: boolean;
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
  localReady: boolean;
  historyWriteFailed: boolean;
  messages: ChatMessage[];
  chats: RecentChat[];
  view: string;
  moreLocal: boolean;
  historyStatus: string;
  historyBackfill: number;
  avatars: Avatar[];
  accountName: string;
  accountPhone: string;
  accountLid: string;
  groupInfo: GroupInfo | null;
  groupInfoFailed: boolean;
}

interface ChatRow {
  id: string;
  title: string;
  preview: string;
  timestamp: number;
  archived: boolean;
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
  @State private messageCount: number = 0;
  @State private chats: ChatRow[] = [];
  @State private draft: string = '';
  @State private sending: boolean = false;
  @State private search: string = '';
  @State private tab: number = 0;
  @State private showLatest: boolean = false;
  @State private historyStatus: string = 'idle';
  @State private moreLocal: boolean = false;
  @State private localReady: boolean = false;
  @State private historyWriteFailed: boolean = false;
  @State private historyBackfill: number = 0;
  @State private accountName: string = '';
  @State private accountPhone: string = '';
  @State private accountLid: string = '';
  @State private avatars: Map<string, string> = new Map();
  @State private showingInfo: boolean = false;
  @State private receiptInfo: ChatMessage | null = null;
  @State private showArchived: boolean = false;
  @State private activeGroup: GroupInfo | null = null;
  @State private groupInfoFailed: boolean = false;
  @State private openingLocal: boolean = false;
  private triedResume: boolean = false;
  private readonly tabsMaterial: PhoneTabMaterial = new PhoneTabMaterial();
  private chatListMounted: boolean = false;
  private firstVisibleMessage: number = 0;
  private gestureTowardHistory: boolean = false;
  private requestedOnGesture: boolean = false;
  private revision: number = 0;
  private expiresAt: number = 0;
  private timer: number = -1;
  private lastSentChat: string = '';
  private lastSentDraft: string = '';
  private readonly drafts: Map<string, string> = new Map();
  private readonly scroller: Scroller = new Scroller();
  private readonly messageSource: ChatMessages = new ChatMessages();
  private readonly visibleAvatars: Set<string> = new Set();
  private readonly avatarRequested: Map<string, number> = new Map();

  onPageShow(): void {
    if (!native || typeof native.snapshot !== 'function') {
      this.status = 'native_error';
      this.feedback = '无法加载消息核心。';
      return;
    }
    if (this.timer < 0) {
      this.refresh();
      this.timer = setInterval(() => {
        this.refresh();
        this.loadVisibleAvatar();
      }, 250);
    }
    if (!this.triedResume && this.status === 'idle') {
      this.triedResume = true;
      void this.resumeSavedSession();
    }
  }

  onPageHide(): void {
    this.stopPolling();
  }

  aboutToDisappear(): void {
    this.stopPolling();
  }

  onBackPress(): boolean {
    if (this.receiptInfo !== null) {
      this.receiptInfo = null;
      return true;
    }
    if (this.showingInfo) {
      this.showingInfo = false;
      return true;
    }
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
    const cameOnline = this.status !== 'online' && snapshot.status === 'online';
    this.status = snapshot.status;
    this.qr = snapshot.qr;
    this.expiresAt = snapshot.expiresAt;
    this.code = this.expiresAt * 1000 > Date.now() ? snapshot.code : '';
    this.pairingError = snapshot.pairingError;
    this.localReady = snapshot.localReady;
    this.historyWriteFailed = snapshot.historyWriteFailed;
    this.historyBackfill = snapshot.historyBackfill;
    this.accountName = snapshot.accountName;
    this.accountPhone = snapshot.accountPhone;
    this.accountLid = snapshot.accountLid;
    this.activeGroup = snapshot.groupInfo?.id === this.selected ? snapshot.groupInfo : null;
    if (this.showingInfo && this.selected.endsWith('@g.us')) {
      this.groupInfoFailed = snapshot.groupInfoFailed;
    }
    if (snapshot.avatars.length !== this.avatars.size) {
      const avatars: Map<string, string> = new Map();
      snapshot.avatars.forEach((avatar: Avatar) => { avatars.set(avatar.id, avatar.url); });
      this.avatars = avatars;
    }
    if (snapshot.localReady || (snapshot.status !== 'idle' && snapshot.status !== 'connecting')) {
      this.openingLocal = false;
    }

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
      this.tab = 0;
      this.selected = '';
      this.showingInfo = false;
      this.avatarRequested.clear();
      this.draft = '';
      this.drafts.clear();
    }
    this.chats = snapshot.chats.map((chat: RecentChat): ChatRow => ({
      id: chat.id,
      title: chat.id === this.accountPhone || chat.id === this.accountLid
        ? (this.accountName.length > 0 ? this.accountName + '（你）' : '给自己发消息')
        : chat.title || this.chatTitle(chat.id),
      preview: chat.preview || '历史消息尚未同步',
      timestamp: chat.timestamp,
      archived: chat.archived > 0
    }));
    if (this.selected.length > 0) {
      this.title = this.chats.find((item: ChatRow): boolean => item.id === this.selected)?.title ?? this.title;
    }
    if (snapshot.view === this.selected) {
      this.historyStatus = snapshot.historyStatus;
      this.moreLocal = snapshot.moreLocal;
      this.updateMessages(snapshot.messages);
      if (cameOnline && this.selected.length > 0 && !snapshot.moreLocal
        && snapshot.historyStatus !== 'loading') {
        this.loadHistory(false);
      }
    }
  }

  private chatTitle(id: string): string {
    const fallback = id.split('@')[0];
    return id.endsWith('@g.us') ? '群聊 · ' + fallback.slice(-6) : fallback;
  }

  private updateMessages(next: ChatMessage[]): void {
    const previousLast = this.messageSource.lastKey();
    this.messageSource.replace(next);
    if (this.receiptInfo !== null) {
      this.receiptInfo = next.find((message: ChatMessage): boolean => message.id === this.receiptInfo?.id) ?? null;
    }
    this.messageCount = next.length;
    if (this.chatListMounted && !this.showLatest && next.length > 0 && previousLast !== this.messageSource.lastKey()) {
      this.scroller.scrollEdge(Edge.Bottom);
    }
  }

  private async sessionDirectory(filesDir: string): Promise<string> {
    const active = filesDir + '/active-session';
    return await fileIo.access(active + '/session.db') ? active : filesDir;
  }

  private async resumeSavedSession(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.openingLocal = true;
    try {
      const directory = await this.sessionDirectory(context.filesDir);
      if (await fileIo.access(directory + '/session.db')) {
        await this.connect();
      }
    } catch (_) {
      this.feedback = '无法检查本地会话。';
    } finally {
      if (this.status !== 'connecting') {
        this.openingLocal = false;
      }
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
      const directory = await this.sessionDirectory(context.filesDir);
      const key = await loadSessionKey(directory);
      try {
        if (!native.start(directory, key, number)) {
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
    this.chatListMounted = false;
    this.firstVisibleMessage = 0;
    this.gestureTowardHistory = false;
    this.requestedOnGesture = false;
    this.showLatest = false;
    this.selected = chat.id;
    this.title = chat.title;
    this.updateMessages([]);
    this.draft = this.drafts.get(chat.id) ?? '';
    this.feedback = '';
    this.moreLocal = false;
    this.loadHistory(false);
  }

  private loadHistory(older: boolean): void {
    if (native.loadChat(this.selected, older)) {
      this.historyStatus = 'loading';
      setTimeout(() => {
        if (this.timer >= 0) {
          this.refresh();
        }
      }, 35);
    } else {
      this.historyStatus = 'failed';
    }
  }

  private loadOlderWhileScrolling(): void {
    if (this.requestedOnGesture || !this.gestureTowardHistory || this.firstVisibleMessage > HISTORY_LOOKAHEAD ||
      this.messageCount === 0 || this.historyStatus === 'loading' ||
      (!this.moreLocal && (this.status !== 'online' || this.historyStatus === 'unavailable'))) {
      return;
    }
    this.requestedOnGesture = true;
    this.loadHistory(true);
  }

  private historyLabel(): string {
    switch (this.historyStatus) {
      case 'loading': return '正在加载历史消息…';
      case 'received': return '已收到 iPhone 的历史同步';
      case 'empty': return 'iPhone 未返回可显示的消息';
      case 'unavailable': return 'iPhone 没有再提供更早的消息';
      case 'timeout': return '暂未收到 iPhone 的历史消息';
      case 'failed': return '历史消息加载失败';
      case 'offline': return '连接后可向 iPhone 请求历史消息';
      default: return '历史消息尚未同步';
    }
  }

  private closeChat(): void {
    this.chatListMounted = false;
    this.showLatest = false;
    this.drafts.set(this.selected, this.draft);
    this.selected = '';
    this.updateMessages([]);
    this.feedback = '';
    native.loadChat('', false);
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

  private rootVisible(): boolean {
    return this.localReady || this.status === 'online';
  }

  private matchingChats(groupsOnly: boolean): ChatRow[] {
    const term = this.search.trim().toLowerCase();
    return this.chats.filter((chat: ChatRow): boolean =>
      (!groupsOnly || chat.id.endsWith('@g.us')) &&
      chat.archived === (!groupsOnly && this.showArchived) &&
      (term.length === 0 || chat.title.toLowerCase().includes(term) ||
        chat.preview.toLowerCase().includes(term)));
  }

  private scrollToLatest(): void {
    if (this.messageCount > 0) {
      this.scroller.scrollEdge(Edge.Bottom);
    }
    this.showLatest = false;
  }

  private openChatInfo(): void {
    this.showingInfo = true;
    if (this.selected.endsWith('@g.us') && this.activeGroup === null) {
      this.groupInfoFailed = !native.groupInfo(this.selected);
    }
  }

  private loadVisibleAvatar(): void {
    if (this.status !== 'online') {
      return;
    }
    const now = Date.now();
    for (const id of this.visibleAvatars) {
      if (!this.avatars.has(id) && now - (this.avatarRequested.get(id) ?? 0) > 3500) {
        if (native.loadAvatar(id)) {
          this.avatarRequested.set(id, now);
        }
        break;
      }
    }
  }

  private groupSender(message: ChatMessage): string {
    if (message.sender.trim().length > 0) {
      return message.sender;
    }
    if (message.author.endsWith('@s.whatsapp.net')) {
      return '+' + message.author.split('@')[0];
    }
    return '群成员';
  }

  @Builder
  private avatar(label: string, size: number, id: string = '') {
    Stack() {
      Text(Array.from(label.trim()).slice(0, 2).join('').toUpperCase())
        .fontSize(size * 0.32).fontWeight(FontWeight.Bold).fontColor(INK).textAlign(TextAlign.Center);
      if ((this.avatars.get(id) ?? '').length > 0) {
        Image(this.avatars.get(id) ?? '')
          .width('100%').height('100%').objectFit(ImageFit.Cover).borderRadius(size / 2);
      }
    }.width(size).height(size).borderRadius(size / 2).backgroundColor(AVATAR_BG)
      .accessibilityLevel('no')
      .onAppear(() => {
        if (id.length > 0) {
          this.visibleAvatars.add(id);
        }
      })
      .onDisAppear(() => { this.visibleAvatars.delete(id); });
  }

  @Builder
  private delivery(message: ChatMessage) {
    Text(message.delivery >= 2 ? '✓✓' : message.delivery === 1 ? '✓' : '')
      .fontSize(12).fontWeight(FontWeight.Medium).fontColor(message.delivery >= 3 ? READ_TICK : MUTED)
      .accessibilityText(message.delivery >= 3 ? '已读，消息信息' :
        message.delivery === 2 ? '已送达，消息信息' : '已发送，消息信息')
      .onClick(() => { this.receiptInfo = message; });
  }

  @Builder
  private header() {
    Row({ space: 11 }) {
      if (this.selected.length > 0) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(19).fontColor([INK]);
        }.width(40).height(40).backgroundColor(PAPER)
          .accessibilityText(this.showingInfo || this.receiptInfo !== null ? '返回消息' : '返回会话列表')
          .onClick(() => {
            if (this.receiptInfo !== null) {
              this.receiptInfo = null;
            } else if (this.showingInfo) {
              this.showingInfo = false;
            } else {
              this.closeChat();
            }
          });
        Row({ space: 10 }) {
          this.avatar(this.title, 38, this.selected);
          Column({ space: 3 }) {
            Text(this.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.status !== 'online' || this.selected.endsWith('@g.us')) {
              Text(this.status === 'online' ? '群聊' : this.connectionLabel()).fontSize(12).fontColor(MUTED);
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        }.layoutWeight(1).onClick(() => this.openChatInfo())
          .accessibilityText(this.title + '，会话信息');
      } else {
        Text('WhatsAqq').fontSize(23).fontWeight(FontWeight.Bold).fontColor(INK);
      }
    }.width('100%').padding({ left: 14, right: 16, top: 9, bottom: 9 })
      .backgroundColor(WHITE).borderWidth({ bottom: 1 }).borderColor(LINE);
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
        if (this.status === 'connecting') {
          Text('正在连接 WhatsApp').fontSize(14).fontColor(MUTED);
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
  private conversationList(groupsOnly: boolean) {
    Column() {
      Column({ space: 12 }) {
        Row({ space: 12 }) {
          Text(groupsOnly ? '群组' : '会话')
            .layoutWeight(1).fontSize(31).fontWeight(FontWeight.Bold).fontColor(INK);
          if (this.status !== 'online' || this.historyBackfill > 0) {
            Text(this.status === 'online' ? '同步历史中' : this.connectionLabel()).fontSize(12).fontColor(MUTED);
          }
        }.width('100%').alignItems(VerticalAlign.Bottom);
        if (this.historyWriteFailed) {
          Text('最新会话暂未写入本机。').fontSize(13).fontColor('#855324');
        }
        if (!groupsOnly && (this.showArchived || this.chats.some((chat: ChatRow): boolean => chat.archived))) {
          Row({ space: 8 }) {
            Button(this.showArchived ? '返回全部会话' : '已归档')
              .fontSize(13).height(34).backgroundColor(PAPER).fontColor(INK)
              .onClick(() => {
                this.showArchived = !this.showArchived;
                this.search = '';
              });
          }.width('100%');
        }
        Row({ space: 9 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([MUTED]);
          TextInput({ placeholder: groupsOnly ? '搜索群组' : '搜索会话', text: this.search })
            .type(InputType.Normal).layoutWeight(1).height(44).fontSize(15)
            .fontColor(INK).placeholderColor(MUTED).backgroundColor(Color.Transparent)
            .onChange((value: string) => this.search = value);
        }.width('100%').padding({ left: 13, right: 6 })
          .backgroundColor(PAPER).borderRadius(13);
      }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: 18, right: 18, top: 14, bottom: 12 });

      if (this.matchingChats(groupsOnly).length === 0) {
        Column({ space: 8 }) {
          Text(this.search.trim().length > 0 ? '没有匹配的会话' : (groupsOnly ? '暂无群组' : '暂无会话'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK);
          if (!groupsOnly && this.search.trim().length === 0) {
            Text('近期会话和新消息将在同步后显示。').fontSize(14).fontColor(MUTED);
          }
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        List() {
          ForEach(this.matchingChats(groupsOnly), (chat: ChatRow) => {
            ListItem() {
              Row({ space: 12 }) {
                this.avatar(chat.title, 48, chat.id);
                Column({ space: 5 }) {
                  Row({ space: 8 }) {
                    Text(chat.title).layoutWeight(1).fontSize(16).fontWeight(FontWeight.Bold)
                      .fontColor(INK).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    Text(conversationTime(chat.timestamp)).fontSize(12).fontColor(MUTED);
                  }.width('100%');
                  Text(chat.preview).fontSize(14).fontColor(MUTED).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }.alignItems(HorizontalAlign.Start).layoutWeight(1);
              }.width('100%').constraintSize({ minHeight: 68 })
                .padding({ top: 10, bottom: 10, left: 12, right: 12 })
                .backgroundColor(WHITE).onClick(() => this.openChat(chat));
            }
          }, (chat: ChatRow): string => JSON.stringify([chat.id, chat.title, chat.timestamp, chat.preview]));
        }.layoutWeight(1).width('100%').padding({ left: 8, right: 8 })
          .contentEndOffset(deviceInfo.sdkApiVersion >= FLOATING_TABS_API ? 80 : 0)
          .divider({ strokeWidth: 1, color: LINE, startMargin: 66, endMargin: 12 })
          .scrollBar(BarState.Off);
      }
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private profile() {
    Column({ space: 16 }) {
      Text('我的').fontSize(29).fontWeight(FontWeight.Bold).fontColor(INK);
      Row({ space: 13 }) {
        this.avatar(this.accountName || 'WA', 58, this.accountPhone || this.accountLid);
        Column({ space: 4 }) {
          Text(this.accountName || 'WhatsApp 账号')
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.accountPhone.length > 0) {
            Text('+' + this.accountPhone.split('@')[0]).fontSize(14).fontColor(MUTED);
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      }.width('100%').padding(14).backgroundColor(WHITE)
        .borderRadius(16).border({ width: 1, color: LINE });
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('设备关联').fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK);
          Text(this.connectionLabel()).fontSize(14).fontColor(MUTED);
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      }.width('100%').padding(14).backgroundColor(WHITE)
        .borderRadius(16).border({ width: 1, color: LINE });
      if (this.canConnect()) {
        Button('重新连接', { type: ButtonType.Normal })
          .fontSize(15).fontColor(WHITE).backgroundColor(INK).borderRadius(12)
          .padding({ left: 16, right: 16 }).enabled(!this.starting)
          .onClick(() => { void this.connect(); });
      } else {
        Button('断开当前连接', { type: ButtonType.Normal })
          .fontSize(15).fontColor(INK).backgroundColor(AVATAR_BG).borderRadius(12)
          .padding({ left: 16, right: 16 })
          .enabled(this.status === 'online' && !this.sending)
          .onClick(() => {
            if (native.stop()) {
              this.refresh();
            }
          });
      }
      Text('再次连接时会使用保存在本机的关联会话。')
        .fontSize(14).fontColor(MUTED);
    }.alignItems(HorizontalAlign.Start).width('100%').height('100%').padding(17);
  }

  @Builder
  private tabLabel(label: string, icon: Resource, index: number) {
    Column({ space: 4 }) {
      SymbolGlyph(icon).fontSize(21).fontColor([this.tab === index ? INK : MUTED]);
      Text(label).fontSize(12).fontWeight(this.tab === index ? FontWeight.Bold : FontWeight.Regular)
        .fontColor(this.tab === index ? INK : MUTED);

    }.width('100%').height('100%').justifyContent(FlexAlign.Center);
  }

  @Builder
  private homeTabs() {
    Tabs({ barPosition: BarPosition.End, index: this.tab }) {
      TabContent() {
        this.conversationList(false);
      }.tabBar(this.tabLabel('会话', $r('sys.symbol.message'), 0));
      TabContent() {
        this.conversationList(true);
      }.tabBar(this.tabLabel('群组', $r('sys.symbol.person_2'), 1));
      TabContent() {
        this.profile();
      }.tabBar(this.tabLabel('我的', $r('sys.symbol.person'), 2));
    }.layoutWeight(1).width('100%').vertical(false).barHeight(59).attributeModifier(this.tabsMaterial)
      .onChange((index: number) => {
        this.tab = index;
        this.search = '';
      });
  }

  @Builder
  private chat() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.messageCount > 0) {
        List({ space: 6, scroller: this.scroller, initialIndex: this.messageCount }) {
          ListItem() {
            if (this.historyStatus !== 'idle' && this.historyStatus !== 'received') {
              Text(this.historyLabel()).fontSize(12).fontColor(MUTED)
                .width('100%').textAlign(TextAlign.Center).padding({ top: 8, bottom: 8 });
            }
          }
          LazyForEach(this.messageSource, (row: MessageRow) => {
            ListItem() {
              Column({ space: 10 }) {
                if (row.day.length > 0) {
                  Text(row.day)
                    .fontSize(12).fontWeight(FontWeight.Medium).fontColor(MUTED)
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .backgroundColor(AVATAR_BG).borderRadius(7).margin({ top: 9, bottom: 3 });
                }
                Row({ space: 7 }) {
                  if (!row.message.outgoing && row.message.chat.endsWith('@g.us')) {
                    this.avatar(this.groupSender(row.message), 28, row.message.author);
                  }
                  Column({ space: 4 }) {
                    if (!row.message.outgoing && row.message.chat.endsWith('@g.us')) {
                      Text(this.groupSender(row.message)).fontSize(13).fontWeight(FontWeight.Bold).fontColor(INK)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }
                    if (row.message.quote.length > 0) {
                      Column({ space: 4 }) {
                        Text('引用消息').fontSize(11).fontWeight(FontWeight.Bold).fontColor(INK);
                        Text(row.message.quote).fontSize(13).fontColor(MUTED).maxLines(2)
                          .textOverflow({ overflow: TextOverflow.Ellipsis });
                      }.alignItems(HorizontalAlign.Start).padding({ left: 9, right: 9, top: 6, bottom: 6 })
                        .backgroundColor('#E2EFEB').borderRadius(6);
                    }
                    Text(row.message.text).fontSize(16).fontColor(INK).copyOption(CopyOptions.LocalDevice);
                    Row({ space: 4 }) {
                      if (row.message.timestamp > 0) {
                        Text(messageClock(row.message.timestamp)).fontSize(11).fontColor(MUTED);
                      }
                      if (row.message.outgoing && row.message.delivery > 0) {
                        this.delivery(row.message);
                      }
                    }.alignSelf(ItemAlign.End);
                  }.alignItems(HorizontalAlign.Start).constraintSize({
                    maxWidth: !row.message.outgoing && row.message.chat.endsWith('@g.us') ? '76%' : '83%'
                  })
                    .padding({ top: 8, left: 12, right: 12, bottom: 7 })
                    .backgroundColor(row.message.outgoing ? MINT : WHITE)
                    .borderRadius(row.message.outgoing
                      ? { topLeft: 15, topRight: 15, bottomLeft: 15, bottomRight: 4 }
                      : { topLeft: 15, topRight: 15, bottomLeft: 4, bottomRight: 15 });
                }.width('100%').alignItems(VerticalAlign.Bottom)
                  .justifyContent(row.message.outgoing ? FlexAlign.End : FlexAlign.Start);
              }.width('100%');
            }
          }, (row: MessageRow): string =>
            JSON.stringify([row.message.id, row.message.outgoing, row.message.author, row.day,
              row.message.delivery, row.message.sender, row.message.groupDelivered, row.message.groupRead]));
        }.width('100%').height('100%').padding({ left: 13, right: 13, top: 8, bottom: 12 })
          .cachedCount(7)
          .scrollBar(BarState.Off)
          .maintainVisibleContentPosition(true)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          .onScrollStart(() => {
            this.gestureTowardHistory = false;
            this.requestedOnGesture = false;
          })
          .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource) => {
            this.gestureTowardHistory = offset < 0 && (source === ScrollSource.DRAG ||
              source === ScrollSource.FLING || source === ScrollSource.OTHER_USER_INPUT);
            this.loadOlderWhileScrolling();
          })
          .onAppear(() => {
            this.chatListMounted = true;
            this.scrollToLatest();
          })
          .onDisAppear(() => { this.chatListMounted = false; })
          .onScrollIndex((start: number, end: number) => {
            this.firstVisibleMessage = start;
            this.showLatest = end >= 0 && end < this.messageCount;
            this.loadOlderWhileScrolling();
          });
      }
      if (this.messageCount === 0) {
        Column({ space: 10 }) {
          if (this.historyStatus === 'loading') {
            LoadingProgress().width(24).height(24).color(INK);
          }
          Text(this.historyLabel()).fontSize(14).fontColor(MUTED);
          if (this.historyStatus !== 'loading' && this.status === 'online') {
            Button('从 iPhone 加载历史')
              .fontSize(13).fontColor(INK).backgroundColor(WHITE)
              .onClick(() => this.loadHistory(true));
          }
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).hitTestBehavior(HitTestMode.Transparent);
      }
      if (this.showLatest) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(19).fontColor([INK]);
        }.width(42).height(42).backgroundColor(WHITE).border({ width: 1, color: LINE })
          .margin({ right: 15, bottom: 12 }).accessibilityText('回到最新消息')
          .onClick(() => this.scrollToLatest());
      }
    }.layoutWeight(1).width('100%');
    if (this.feedback.length > 0) {
      Text(this.feedback).fontSize(13).fontColor('#855324').padding(6);
    }
    Row({ space: 8 }) {
      TextArea({ placeholder: '输入消息', text: this.draft })
        .layoutWeight(1).constraintSize({ minHeight: 44, maxHeight: 128 })
        .borderRadius(15).maxLength(4000).fontSize(16).fontColor(INK)
        .placeholderColor(MUTED).backgroundColor(PAPER)
        .onChange((value: string) => this.draft = value);
      Button(this.sending ? '发送中' : '发送', { type: ButtonType.Normal })
        .height(44).borderRadius(14).backgroundColor(INK).fontColor(WHITE)
        .enabled(this.status === 'online' && !this.sending && this.draft.trim().length > 0)
        .onClick(() => this.send());
    }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 }).backgroundColor(WHITE);
  }

  @Builder
  private messageInfo(message: ChatMessage) {
    Column({ space: 14 }) {
      Text('消息信息').fontSize(27).fontWeight(FontWeight.Bold).fontColor(INK);
      Text(message.text).fontSize(16).fontColor(INK).textAlign(TextAlign.Start)
        .width('100%').maxLines(5).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding(14).backgroundColor(MINT).borderRadius(13);
      Text(messageDay(message.timestamp) + ' ' + messageClock(message.timestamp)).fontSize(13).fontColor(MUTED);
      if (message.chat.endsWith('@g.us')) {
        Text('已确认送达的成员  ' + message.groupDelivered).fontSize(16).fontColor(INK);
        Text('已确认已读的成员  ' + message.groupRead).fontSize(16).fontColor(INK);
      } else {
        Text(message.delivery >= 3 ? '已读' : message.delivery === 2 ? '已送达' : '已发送')
          .fontSize(16).fontColor(message.delivery >= 3 ? READ_TICK : INK);
      }
    }.alignItems(HorizontalAlign.Start).layoutWeight(1).width('100%').padding(20);
  }

  @Builder
  private chatInfo() {
    List({ space: 10 }) {
      ListItem() {
        Column({ space: 14 }) {
          this.avatar(this.activeGroup?.subject || this.title, 82, this.selected);
          Text(this.activeGroup?.subject || this.title)
            .fontSize(25).fontWeight(FontWeight.Bold).fontColor(INK).textAlign(TextAlign.Center);
          if (this.selected.endsWith('@s.whatsapp.net')) {
            Text('+' + this.selected.split('@')[0]).fontSize(16).fontColor(MUTED);
          } else if (this.selected.endsWith('@g.us')) {
            if (this.activeGroup !== null) {
              Text(this.activeGroup.current ? this.activeGroup.total.toString() + ' 位成员'
                : this.activeGroup.from_messages ? '已同步 ' + this.activeGroup.total.toString() + ' 位发言人'
                : '已同步 ' + this.activeGroup.total.toString() + ' 位成员').fontSize(15).fontColor(MUTED);
              if (this.activeGroup.description.length > 0) {
                Text(this.activeGroup.description).fontSize(15).fontColor(INK).textAlign(TextAlign.Center);
              }
            } else if (this.groupInfoFailed) {
              Button('重新加载群聊信息').fontSize(14).backgroundColor(INK).fontColor(WHITE)
                .onClick(() => this.openChatInfo());
            } else {
              LoadingProgress().height(24).width(24).color(INK).accessibilityText('正在加载群聊信息');
            }
          }
        }.width('100%').padding({ left: 20, right: 20, top: 30, bottom: 18 });
      }
      ForEach(this.activeGroup?.members ?? [], (member: GroupMember) => {
        ListItem() {
          Row({ space: 12 }) {
            this.avatar(member.name || '群成员', 40, member.id);
            Text(member.name || '群成员').fontSize(16).fontColor(INK).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (member.admin) {
              Text('群管理员').fontSize(12).fontColor(MUTED);
            }
          }.width('100%').padding({ left: 14, right: 14, top: 8, bottom: 8 });
        }
      }, (member: GroupMember): string => member.id);
    }.layoutWeight(1).width('100%').padding({ left: 12, right: 12, bottom: 14 })
      .scrollBar(BarState.Off).backgroundColor(WHITE);
  }

  build() {
    Column() {
      if (this.selected.length > 0) {
        this.header();
        if (this.receiptInfo !== null) {
          this.messageInfo(this.receiptInfo);
        } else if (this.showingInfo) {
          this.chatInfo();
        } else {
          this.chat();
        }
      } else if (this.rootVisible()) {
        this.homeTabs();
      } else if (this.openingLocal) {
        Column({ space: 12 }) {
          LoadingProgress().width(28).height(28).color(INK);
          Text('正在打开本地会话').fontSize(15).fontColor(MUTED);
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        this.header();
        this.pairing();
      }
    }.width('100%').height('100%').backgroundColor(PAPER);
  }
}
