import { SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import native from 'libwhatsaqq.so';
import { AvatarCache } from '../service/AvatarCache';
import { DARK_WALLPAPERS, LIGHT_WALLPAPERS } from '../service/Appearance';
import { loadSessionKey } from '../service/SessionKey';
import { conversationTime, messageClock, messageDay } from '../service/MessageTime';

const PAPER = $r('app.color.app_paper');
const IMMERSIVE_MATERIAL_API = 26;
const GLASS_AVAILABLE = deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API &&
  uiMaterial.isImmersiveMaterialSupported();
const HISTORY_LOOKAHEAD = 12;
const CHAT_SEARCH_DRAG = 14;
const HOME_INSET = 17;
const HOME_TOP = 10;
const HOME_ACTION_HEIGHT = 50;
const COMPACT_TITLE_OFFSET = 38;
const WHITE = $r('app.color.app_surface');
const INK = $r('app.color.app_ink');
const MUTED = $r('app.color.app_muted');
const MINT = $r('app.color.app_selected');
const LINE = $r('app.color.app_line');
const ROW_SEPARATOR = $r('app.color.app_row_separator');
const ACTION_GREEN = '#008546';
const AVATAR_BG = $r('app.color.app_avatar');
// ZapFast's light conversation palette (src/theme.rs).
const CHAT_CANVAS = $r('app.color.zap_chat_canvas');
const BUBBLE_IN = $r('app.color.zap_bubble_in');
const BUBBLE_OUT = $r('app.color.zap_bubble_out');
const BUBBLE_TEXT = $r('app.color.zap_bubble_text');
const BUBBLE_META = $r('app.color.zap_bubble_meta');
const READ_TICK = $r('app.color.zap_read');
const BUBBLE_RADIUS = 10;

function glass(style: uiMaterial.ImmersiveStyle): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({ style: style, colorInvert: true, interactive: true, lightEffect: {} });
}

const QUICK_REACTIONS: string[] = ['👍', '❤️', '😂', '😮', '😢', '🙏', '👏'];
const EMOJI_CHOICES: string[] = [
  '😀', '😃', '😄', '😁', '😆', '😅', '😂', '🤣', '😊', '🙂', '😉', '😍', '🥰', '😘', '😋', '😎',
  '🤔', '🤨', '😐', '😏', '🙄', '🤗', '🤭', '🤫', '😮', '😲', '😳', '🥺', '😢', '😭', '😡', '😴',
  '❤️', '🩷', '🧡', '💛', '💚', '💙', '💜', '🤍', '👍', '👎', '👏', '🙌', '🙏', '🤝', '👋', '✌️',
  '🎉', '🎂', '🔥', '✨', '✅', '💯', '👀', '💡', '🌟', '🫶', '☀️', '🌙', '☕', '🍕', '🧋', '🎈'
];

class HeaderButtonMaterial implements AttributeModifier<ButtonAttribute> {
  private readonly primary: boolean;

  constructor(primary: boolean) {
    this.primary = primary;
  }

  applyNormalAttribute(button: ButtonAttribute): void {
    if (GLASS_AVAILABLE) {
      button.backgroundColor(Color.Transparent).systemMaterial(this.primary
        ? new uiMaterial.ImmersiveMaterial({
          style: uiMaterial.ImmersiveStyle.THIN,
          materialColor: ACTION_GREEN,
          applyShadow: false,
          colorInvert: false,
          interactive: true,
          lightEffect: {}
        }) : new uiMaterial.ImmersiveMaterial({
          style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
          materialColor: Color.Transparent,
          applyShadow: false,
          colorInvert: true,
          interactive: true,
          lightEffect: {}
        }));
    } else {
      button.backgroundColor(this.primary ? ACTION_GREEN : Color.Transparent);
    }
  }
}

class PhoneTabMaterial implements AttributeModifier<TabsAttribute> {
  private readonly safeBottom: number;

  constructor(safeBottom: number) {
    this.safeBottom = safeBottom;
  }
  applyNormalAttribute(tabs: TabsAttribute): void {
    if (deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API) {
      tabs.barOverlap(true).barFloatingStyle({
        barSideMargin: 18,
        barBottomMargin: 10 + this.safeBottom,
        maskColor: Color.Transparent,
        systemMaterial: GLASS_AVAILABLE ? glass(uiMaterial.ImmersiveStyle.ULTRA_THIN) : undefined
      });
    } else {
      tabs.barHeight(59 + this.safeBottom).barBackgroundColor(WHITE).divider({ strokeWidth: 1, color: LINE });
    }
  }
}

class SwitchMaterial implements AttributeModifier<ToggleAttribute> {
  applyNormalAttribute(toggle: ToggleAttribute): void {
    if (GLASS_AVAILABLE) {
      toggle.systemMaterial(glass(uiMaterial.ImmersiveStyle.THIN));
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
  reaction: string;
  editedAt: number;
}

interface MessageRow {
  message: ChatMessage;
  day: string;
  tailed: boolean;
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
    const previous = this.items[index - 1];
    const newDay = index === 0 || day !== messageDay(previous.timestamp);
    return {
      message: message,
      day: newDay ? day : '',
      tailed: newDay || previous.outgoing !== message.outgoing || previous.author !== message.author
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
        if (previous[oldIndex].delivery !== next[index].delivery || previous[oldIndex].reaction !== next[index].reaction || previous[oldIndex].editedAt !== next[index].editedAt || previous[oldIndex].sender !== next[index].sender ||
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
  preview_outgoing: number;
  preview_delivery: number;
  archived: number;
  unread: number;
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

interface ChatList {
  name: string;
  chats: string[];
}

interface DirectoryEntry {
  id: string;
  title: string;
  subtitle: string;
}

interface CallEntry {
  id: string;
  chat: string;
  direction: string;
  timestamp: number;
  video: boolean;
  duration: number;
}

interface StatusEntry {
  id: string;
  author: string;
  sender: string;
  text: string;
  timestamp: number;
}

interface ShellSnapshot {
  calls: CallEntry[];
  callsState: string;
  favorites: string[];
  lists: ChatList[];
  statuses: StatusEntry[];
  channels: DirectoryEntry[];
  communities: DirectoryEntry[];
  channelsState: string;
  communitiesState: string;
  communityCreateState: string;
  profileSaveState: string;
  contacts: DirectoryEntry[];
  messageActionState: string;
  composeState: string;
  composeChat: string;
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
  shell: ShellSnapshot;
}

interface ChatRow {
  id: string;
  title: string;
  preview: string;
  previewOutgoing: boolean;
  previewDelivery: number;
  timestamp: number;
  archived: boolean;
  unread: number;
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
  @State private conversationWidth: number = 0;
  @State private chats: ChatRow[] = [];
  @State private draft: string = '';
  @State private sending: boolean = false;
  @State private search: string = '';
  @State private chatSearchVisible: boolean = false;
  @State private appearanceTheme: string = 'system';
  @StorageLink('whatsaqqTopInset') private systemTop: number = 0;
  @StorageLink('whatsaqqBottomInset') private systemBottom: number = 0;
  @StorageLink('whatsaqqColorMode') private systemColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  @State private lightWallpaperColor: string = '';
  @State private darkWallpaperColor: string = '';
  @State private wallpaperDoodles: boolean = true;
  @State private wallpaperPicture: string = '';
  @State private tab: number = 3;
  @State private category: number = 0;
  @State private listFilter: string = '';
  @State private panel: string = '';
  @State private calls: CallEntry[] = [];
  @State private callsState: string = 'idle';
  @State private favorites: string[] = [];
  @State private lists: ChatList[] = [];
  @State private statuses: StatusEntry[] = [];
  @State private channels: DirectoryEntry[] = [];
  @State private communities: DirectoryEntry[] = [];
  @State private contacts: DirectoryEntry[] = [];
  @State private channelsState: string = 'idle';
  @State private communitiesState: string = 'idle';
  @State private communityName: string = '';
  @State private settingsQuery: string = '';
  @State private profileName: string = '';
  @State private profileSaveState: string = 'idle';
  @State private communityCreateState: string = 'idle';
  @State private favoriteCallsOnly: boolean = false;
  @State private composeState: string = 'idle';
  @State private composeNumber: string = '';
  @State private composeMode: string = 'directory';
  @State private composeName: string = '';
  @State private composeMembers: string[] = [];
  @State private composeSearch: string = '';
  @State private photoPath: string = '';
  @State private photoChat: string = '';
  @State private preparingPhoto: boolean = false;
  @State private composerTray: string = '';
  @State private attachmentText: string = '';
  @State private attachmentDetail: string = '';
  @State private contactToShare: DirectoryEntry | null = null;
  @State private pollMultiple: boolean = true;
  @State private documentUri: string = '';
  @State private documentName: string = '';
  @State private replyTo: ChatMessage | null = null;
  @State private cameraError: string = '';
  @State private missedOnly: boolean = false;
  @State private messageActionTarget: ChatMessage | null = null;
  @State private messageActionState: string = 'idle';
  @State private forwardingTo: ChatRow | null = null;
  @State private editDraft: string = '';
  @State private forwardingSearch: string = '';
  @State private selectedCall: CallEntry | null = null;
  @State private selectedStatus: StatusEntry | null = null;
  @State private listName: string = '';
  @State private listMembers: string[] = [];
  @State private showLatest: boolean = false;
  @State private compactTitle: boolean[] = [false, false, false, false, false];
  @State private chatInputInset: number = 56;
  @State private historyStatus: string = 'idle';
  @State private moreLocal: boolean = false;
  @State private localReady: boolean = false;
  @State private historyWriteFailed: boolean = false;
  @State private historyBackfill: number = 0;
  @State private accountName: string = '';
  @State private accountPhone: string = '';
  @State private accountLid: string = '';
  @State private cachedAvatars: Map<string, string> = new Map();
  @State private avatars: Map<string, string> = new Map();
  @State private showingInfo: boolean = false;
  @State private receiptInfo: ChatMessage | null = null;
  @State private showArchived: boolean = false;
  @State private activeGroup: GroupInfo | null = null;
  @State private groupInfoFailed: boolean = false;
  @State private openingLocal: boolean = false;
  private triedResume: boolean = false;
  private askedForFavorites: boolean = false;
  private askedForCalls: boolean = false;
  private readonly menuMaterial: uiMaterial.ImmersiveMaterial | undefined =
    GLASS_AVAILABLE ? glass(uiMaterial.ImmersiveStyle.THICK) : undefined;
  private readonly tabController: TabsController = new TabsController();
  private readonly headerMaterial: HeaderButtonMaterial = new HeaderButtonMaterial(false);
  private readonly primaryHeaderMaterial: HeaderButtonMaterial = new HeaderButtonMaterial(true);
  private readonly switchMaterial: SwitchMaterial = new SwitchMaterial();
  private chatListMounted: boolean = false;
  private firstVisibleMessage: number = 0;
  private gestureTowardHistory: boolean = false;
  private requestedOnGesture: boolean = false;
  private revision: number = 0;
  private expiresAt: number = 0;
  private timer: number = -1;
  private lastSentChat: string = '';
  private lastSentDraft: string = '';
  private lastSentPhoto: string = '';
  private lastSentReply: string = '';
  private sendingAttachment: boolean = false;
  private readonly drafts: Map<string, string> = new Map();
  private readonly replyDrafts: Map<string, ChatMessage> = new Map();
  private readonly scroller: Scroller = new Scroller();
  private readonly updatesScroller: Scroller = new Scroller();
  private readonly callsScroller: Scroller = new Scroller();
  private readonly communitiesScroller: Scroller = new Scroller();
  private readonly profileScroller: Scroller = new Scroller();
  private readonly conversationScroller: Scroller = new Scroller();
  private chatSearchHandled: boolean = false;
  private appearanceLoaded: boolean = false;
  private readonly messageSource: ChatMessages = new ChatMessages();
  private avatarCache: AvatarCache | undefined;
  private avatarAccount: string = '';
  private readonly avatarDownloads: Set<string> = new Set();
  private readonly visibleAvatars: Set<string> = new Set();
  private readonly avatarRequested: Map<string, number> = new Map();

  onPageShow(): void {
    if (!this.appearanceLoaded) {
      this.appearanceLoaded = true;
      void this.loadAppearance();
    }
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
    if (this.panel.length > 0) {
      this.closePanel();
      return true;
    }
    if (this.receiptInfo !== null) {
      this.receiptInfo = null;
      return true;
    }
    if (this.showingInfo) {
      this.showingInfo = false;
      return true;
    }
    if (this.selected.length === 0) {
      if (this.tab === 3 && this.showArchived) {
        this.showArchived = false;
        this.resetChatSearch();
        return true;
      }
      return false;
    }
    if (this.composerTray.length > 0) {
      this.dismissComposerTray();
    } else {
      this.closeChat();
    }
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
    this.loadCachedAvatars();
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
      if (!snapshot.sendFailed && this.lastSentPhoto.length > 0 && this.lastSentPhoto === this.photoPath) {
        this.clearPhoto();
      }
      if (!snapshot.sendFailed && this.lastSentReply.length > 0 &&
        this.replyDrafts.get(this.lastSentChat)?.id === this.lastSentReply) {
        this.replyDrafts.delete(this.lastSentChat);
        if (this.selected === this.lastSentChat && this.replyTo?.id === this.lastSentReply) {
          this.replyTo = null;
        }
      }
      if (this.sendingAttachment && !snapshot.sendFailed && this.selected === this.lastSentChat) {
        this.composerTray = '';
        this.documentUri = '';
      }
      this.sendingAttachment = false;
      this.lastSentReply = '';
      this.lastSentPhoto = '';
      this.lastSentChat = '';
      this.lastSentDraft = '';
    }
    this.sending = snapshot.sending;
    if (this.status === 'unlinked') {
      this.tabController.changeIndex(3);
      this.panel = '';
      this.clearPhoto();
      this.category = 0;
      this.resetChatSearch();
      this.listFilter = '';
      this.askedForFavorites = false;
      this.askedForCalls = false;
      this.selected = '';
      this.showingInfo = false;
      this.avatarRequested.clear();
      this.draft = '';
      this.drafts.clear();
      this.replyDrafts.clear();
      this.replyTo = null;
    }
    // Keep metadata-only conversations in the native archive for history backfill.
    this.chats = snapshot.chats
      .filter((chat: RecentChat): boolean => chat.preview.length > 0)
      .map((chat: RecentChat): ChatRow => this.chatRow(chat));
    this.calls = snapshot.shell.calls;
    this.callsState = snapshot.shell.callsState;
    this.favorites = snapshot.shell.favorites;
    this.lists = snapshot.shell.lists;
    this.statuses = snapshot.shell.statuses.filter((entry: StatusEntry): boolean =>
      entry.timestamp > Date.now() / 1000 - 86400);
    this.channels = snapshot.shell.channels;
    this.communities = snapshot.shell.communities;
    this.contacts = snapshot.shell.contacts;
    this.channelsState = snapshot.shell.channelsState;
    this.communitiesState = snapshot.shell.communitiesState;
    if (this.panel === 'profile-edit' && this.profileSaveState === 'loading') {
      this.profileSaveState = snapshot.shell.profileSaveState;
      if (this.profileSaveState === 'ready') {
        this.panel = '';
      }
    }
    if (this.panel === 'community-new' && this.communityCreateState === 'loading') {
      this.communityCreateState = snapshot.shell.communityCreateState;
      if (this.communityCreateState === 'ready') {
        this.panel = '';
      }
    }
    if (this.messageActionState === 'loading' && snapshot.shell.messageActionState !== 'loading') {
      this.messageActionState = snapshot.shell.messageActionState;
      if (this.messageActionState === 'ready' && this.messageActionTarget !== null && this.isMessageActionPanel()) {
        this.closePanel();
      } else if (this.messageActionState === 'failed' && this.selected.length > 0 && !this.isMessageActionPanel()) {
        this.feedback = '消息操作未确认，请稍后重试。';
      }
    }
    if (this.panel === 'compose' && this.composeState === 'loading') {
      this.composeState = snapshot.shell.composeState;
      if (this.composeState === 'ready') {
        const chat = snapshot.chats.find((entry: RecentChat): boolean => entry.id === snapshot.shell.composeChat);
        if (chat !== undefined) {
          this.panel = '';
          this.openChat(this.chatRow(chat));
        } else {
          this.composeState = 'failed';
        }
      }
    }
    if (cameOnline) {
      this.loadActiveTab(false);
      if (this.category === 2) {
        this.loadFavorites();
      }
    }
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

  private chatRow(chat: RecentChat): ChatRow {
    const own = chat.id === this.accountPhone || chat.id === this.accountLid;
    return {
      id: chat.id,
      title: own ? (this.accountName ? this.accountName + '（你）' : '给自己发消息')
        : chat.title.trim().replace(/^~\s*/, '') || this.chatTitle(chat.id),
      preview: chat.preview,
      previewOutgoing: chat.preview_outgoing > 0,
      previewDelivery: chat.preview_delivery,
      timestamp: chat.timestamp,
      archived: chat.archived > 0,
      unread: chat.unread
    };
  }

  private loadActiveTab(force: boolean, index: number = this.tab): void {
    if (this.status !== 'online') {
      return;
    }
    if (index === 0 && (force || this.channelsState === 'idle')) {
      native.shellAction('channels', '');
    }
    if (index === 1 && (force || !this.askedForCalls) && native.shellAction('calls', '')) {
      this.askedForCalls = true;
    }
    if (index === 2 && (force || this.communitiesState === 'idle')) {
      native.shellAction('communities', '');
    }
  }

  private loadFavorites(): void {
    if (this.status === 'online' && !this.askedForFavorites && native.shellAction('favorites', '')) {
      this.askedForFavorites = true;
    }
  }

  private isMessageActionPanel(): boolean {
    return this.panel === 'message-forward' || this.panel === 'message-delete' || this.panel === 'message-edit' || this.panel === 'reaction-picker';
  }

  private isSheetPanel(): boolean {
    return this.panel === 'compose' || this.isMessageActionPanel();
  }

  private closePanel(): void {
    if (this.panel === 'compose' && this.photoChat.length === 0) {
      this.clearPhoto();
    }
    if (this.isMessageActionPanel()) {
      this.messageActionTarget = null;
      this.forwardingTo = null;
    }
    this.panel = '';
  }

  private clearPhoto(): void {
    const path = this.photoPath;
    this.photoPath = '';
    this.photoChat = '';
    if (path.length > 0) {
      void fileIo.unlink(path).catch(() => {});
    }
  }

  private async takePhoto(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const path = context.cacheDir + '/camera-' + Date.now().toString() + '.jpg';
    const chat = this.selected;
    let keep = false;
    try {
      const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE);
      await fileIo.close(file);
      const profile = new cameraPicker.PickerProfile();
      profile.cameraPosition = camera.CameraPosition.CAMERA_POSITION_BACK;
      profile.saveUri = fileUri.getUriFromPath(path);
      const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);
      if (result.resultCode === 0 && this.selected === chat && (await fileIo.stat(path)).size > 0) {
        keep = true;
        this.clearPhoto();
        this.photoPath = path;
        this.photoChat = chat;
        if (chat.length === 0) {
          this.beginCompose();
        }
      }
    } catch (_) {
      if (chat.length > 0) {
        this.feedback = '无法打开相机，请重试。';
      } else {
        this.cameraError = '无法打开相机，请重试。';
        this.panel = 'camera';
      }
    } finally {
      if (!keep) {
        void fileIo.unlink(path).catch(() => {});
      }
    }
  }

  private async choosePhoto(): Promise<void> {
    const chat = this.selected;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const path = context.cacheDir + '/attachment-' + Date.now().toString() + '.jpg';
    let keep = false;
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const selection = await new photoAccessHelper.PhotoViewPicker().select(options);
      if (selection.photoUris.length === 0 || this.selected !== chat) {
        return;
      }
      const source = await fileIo.open(selection.photoUris[0], fileIo.OpenMode.READ_ONLY);
      try {
        await fileIo.copyFile(source.fd, path);
      } finally {
        await fileIo.close(source);
      }
      if (this.selected === chat) {
        this.clearPhoto();
        this.photoPath = path;
        this.photoChat = chat;
        keep = true;
      }
    } catch (_) {
      this.feedback = '无法读取选中的照片。';
    } finally {
      if (!keep) {
        void fileIo.unlink(path).catch(() => {});
      }
    }
  }

  private dismissComposerTray(): void {
    if (this.composerTray.length > 0) {
      this.composerTray = '';
      this.getUIContext().getFocusController().clearFocus();
    }
  }

  private openAttachment(kind: string): void {
    this.attachmentText = '';
    this.attachmentDetail = '';
    this.contactToShare = null;
    this.documentUri = '';
    this.documentName = '';
    this.feedback = '';
    this.composerTray = kind;
    if (kind === 'contact') {
      native.shellAction('contacts', '');
    }
  }

  private queueAttachment(payload: string, bytes: Uint8Array = new Uint8Array(0)): void {
    if (this.sending || !native.sendAttachment(this.selected, payload, bytes)) {
      this.feedback = '无法发送附件，请检查输入和连接。';
      return;
    }
    this.sending = true;
    this.sendingAttachment = true;
    this.lastSentChat = this.selected;
    this.lastSentDraft = '';
    this.lastSentPhoto = '';
    this.lastSentReply = '';
    this.feedback = '';
  }

  private async chooseDocument(): Promise<void> {
    const chat = this.selected;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.openAttachment('document');
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const files = await new picker.DocumentViewPicker(context).select(options);
      const uri = files[0];
      if (uri && this.selected === chat && this.composerTray === 'document') {
        this.documentUri = uri;
        this.documentName = decodeURIComponent(uri.split('/').pop() ?? '文档').slice(0, 230);
      }
    } catch (_) {
      this.feedback = '无法打开文件选择器。';
    }
  }

  private async sendDocument(): Promise<void> {
    if (!this.documentUri || this.preparingPhoto || this.sending) {
      return;
    }
    const chat = this.selected;
    const uri = this.documentUri;
    this.preparingPhoto = true;
    try {
      const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const size = (await fileIo.stat(file.fd)).size;
        if (size <= 0 || size > 25 * 1024 * 1024) {
          this.feedback = '请选择 25 MB 以内的非空文档。';
          return;
        }
        const buffer = new ArrayBuffer(size);
        const read = await fileIo.read(file.fd, buffer);
        if (read !== size) {
          this.feedback = '未能完整读取文件，请重新选择。';
        } else if (this.selected === chat && this.documentUri === uri) {
          this.queueAttachment(JSON.stringify({ kind: 'document', name: this.documentName }), new Uint8Array(buffer));
        }
      } finally {
        await fileIo.close(file);
      }
    } catch (_) {
      this.feedback = '无法读取选中的文档。';
    } finally {
      this.preparingPhoto = false;
    }
  }

  private sendStructuredAttachment(): void {
    const title = this.attachmentText.trim();
    if (this.composerTray === 'location') {
      const latitude = Number(title);
      const longitude = Number(this.attachmentDetail.trim());
      if (!title || !this.attachmentDetail.trim() || !Number.isFinite(latitude) || !Number.isFinite(longitude) ||
        Math.abs(latitude) > 90 || Math.abs(longitude) > 180) {
        this.feedback = '请输入有效的纬度和经度。';
        return;
      }
      this.queueAttachment(JSON.stringify({ kind: 'location', latitude: latitude, longitude: longitude }));
    } else if (this.composerTray === 'poll') {
      const options = this.attachmentDetail.split('\n').map((item: string): string => item.trim())
        .filter((item: string): boolean => item.length > 0);
      if (!title || options.length < 2 || options.length > 12 || new Set(options).size !== options.length) {
        this.feedback = '请输入投票问题和 2 至 12 个不同的选项。';
        return;
      }
      this.queueAttachment(JSON.stringify({ kind: 'poll', title: title, options: options, multiple: this.pollMultiple }));
    } else if (this.composerTray === 'contact' && this.contactToShare !== null) {
      this.queueAttachment(JSON.stringify({
        kind: 'contact', name: this.contactToShare.title, number: this.contactToShare.id.split('@')[0]
      }));
    } else if (this.composerTray === 'event') {
      const parts = this.attachmentDetail.trim().match(/^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/);
      if (!title || parts === null) {
        this.feedback = '请输入活动名称和本机时间，格式为 YYYY-MM-DD HH:mm。';
        return;
      }
      const start = new Date(Number(parts[1]), Number(parts[2]) - 1, Number(parts[3]), Number(parts[4]), Number(parts[5]));
      if (start.getMonth() !== Number(parts[2]) - 1 || start.getDate() !== Number(parts[3]) ||
        start.getHours() !== Number(parts[4]) || start.getMinutes() !== Number(parts[5]) ||
        start.getTime() <= Date.now()) {
        this.feedback = '请选择有效的未来时间。';
        return;
      }
      this.queueAttachment(JSON.stringify({ kind: 'event', title: title, start: Math.floor(start.getTime() / 1000) }));
    }
  }

  private startReply(message: ChatMessage): void {
    this.replyTo = message;
    this.replyDrafts.set(message.chat, message);
    this.composerTray = '';
  }

  private cancelReply(): void {
    this.replyDrafts.delete(this.selected);
    this.replyTo = null;
  }

  private beginCompose(): void {
    this.composeNumber = '';
    this.composeMode = 'directory';
    this.composeName = '';
    this.composeMembers = [];
    this.composeSearch = '';
    this.composeState = 'idle';
    this.panel = 'compose';
    native.shellAction('contacts', '');
  }

  private submitCompose(): void {
    const name = this.composeName.trim();
    if (this.composeState === 'loading') {
      return;
    }
    if (this.composeMode === 'group') {
      this.composeState = native.shellAction('compose-group',
        JSON.stringify({ name: name, members: this.composeMembers })) ? 'loading' : 'failed';
      return;
    }
    const number = this.composeNumber.replace(/[+ ()-]/g, '');
    if (!/^[0-9]{7,15}$/.test(number)) {
      this.composeState = 'invalid';
      return;
    }
    this.composeState = native.shellAction('compose-contact',
      JSON.stringify({ name: name, number: number })) ? 'loading' : 'failed';
  }

  private contactMatches(title: string, id: string): boolean {
    const query = this.composeSearch.trim().toLowerCase();
    const digits = query.replace(/[+ ()-]/g, '');
    return title.toLowerCase().includes(query) || (/^[0-9]+$/.test(digits) && id.split('@')[0].includes(digits));
  }

  private findContact(number: string): void {
    if (this.composeState === 'loading') {
      return;
    }
    const digits = number.replace(/[+ ()-]/g, '');
    if (!/^[0-9]{7,15}$/.test(digits)) {
      this.composeState = 'invalid';
      return;
    }
    this.composeState = native.shellAction('compose', digits) ? 'loading' : 'failed';
  }

  private startLists(name: string = ''): void {
    this.listName = name;
    const found = this.lists.find((list: ChatList): boolean => list.name === name);
    this.listMembers = found === undefined ? [] : [...found.chats];
    this.panel = 'lists';
  }

  private chooseListMember(id: string): void {
    this.listMembers = this.listMembers.includes(id) ? this.listMembers.filter((item: string) => item !== id)
      : [...this.listMembers, id];
  }

  private saveChatList(): void {
    const name = this.listName.trim();
    if (name.length === 0 || this.listMembers.length === 0) {
      return;
    }
    const list: ChatList = { name: name, chats: this.listMembers };
    if (native.shellAction('list-save', JSON.stringify(list))) {
      this.panel = '';
      this.tabController.changeIndex(3);
      this.category = 4;
      this.listFilter = name;
      this.showArchived = false;
      this.resetChatSearch();
    }
  }

  private pickCategory(category: number, list: string = ''): void {
    this.category = category;
    this.listFilter = list;
    if (category === 2) {
      this.loadFavorites();
    }
  }

  private matchingCalls(): CallEntry[] {
    return this.calls.filter((call: CallEntry): boolean =>
      (!this.missedOnly || call.direction === 'missed') &&
      (!this.favoriteCallsOnly || this.favorites.includes(call.chat)));
  }

  private startCommunity(): void {
    this.communityName = '';
    this.communityCreateState = 'idle';
    this.panel = 'community-new';
  }

  private createCommunity(): void {
    if (this.communityCreateState !== 'loading' &&
      native.shellAction('community-create', this.communityName.trim())) {
      this.communityCreateState = 'loading';
    }
  }

  private callTitle(id: string): string {
    return this.chats.find((chat: ChatRow): boolean => chat.id === id)?.title
      || this.contacts.find((contact: DirectoryEntry): boolean => contact.id === id)?.title || this.chatTitle(id);
  }

  private callKind(call: CallEntry): string {
    return (call.direction === 'outgoing' ? '呼出' : call.direction === 'missed' ? '未接' : '来电') +
      (call.video ? ' · 视频' : ' · 语音');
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
    if (this.photoPath.length > 0 && this.photoChat.length === 0) {
      this.photoChat = chat.id;
    }
    this.getUIContext().getFocusController().clearFocus();
    this.chatListMounted = false;
    this.firstVisibleMessage = 0;
    this.gestureTowardHistory = false;
    this.requestedOnGesture = false;
    this.showLatest = false;
    this.selected = chat.id;
    this.title = chat.title;
    this.updateMessages([]);
    this.draft = this.drafts.get(chat.id) ?? '';
    this.replyTo = this.replyDrafts.get(chat.id) ?? null;
    this.composerTray = '';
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

  private async send(): Promise<void> {
    if (this.sending || this.preparingPhoto) {
      return;
    }
    const chat = this.selected;
    const text = this.draft;
    const path = chat === this.photoChat ? this.photoPath : '';
    const target = this.replyTo;
    const reply = target === null ? '' : JSON.stringify({ id: target.id, author: target.author, outgoing: target.outgoing });
    let queued = false;
    if (path.length > 0) {
      this.preparingPhoto = true;
      try {
        const bytes = await this.encodePhoto(path);
        if (this.selected === chat && this.photoPath === path) {
          queued = native.sendPhoto(chat, text, bytes, reply);
        }
      } catch (_) {
        this.feedback = '无法读取这张照片。';
        return;
      } finally {
        this.preparingPhoto = false;
      }
    } else {
      queued = reply.length > 0 ? native.sendReply(chat, text, reply) : native.send(chat, text);
    }
    if (!queued) {
      this.feedback = '当前无法发送，请检查连接。';
      return;
    }
    this.lastSentChat = chat;
    this.lastSentDraft = text;
    this.lastSentPhoto = path;
    this.lastSentReply = target?.id ?? '';
    this.composerTray = '';
    this.feedback = '';
    this.sending = true;
  }

  private async encodePhoto(path: string): Promise<Uint8Array> {
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    const source = image.createImageSource(file.fd);
    const packer = image.createImagePacker();
    try {
      const info = await source.getImageInfo();
      const scale = Math.min(1, 1600 / Math.max(info.size.width, info.size.height));
      const pixels = await source.createPixelMap({ desiredSize: {
        width: Math.max(1, Math.round(info.size.width * scale)),
        height: Math.max(1, Math.round(info.size.height * scale))
      } });
      try {
        return new Uint8Array(await packer.packing(pixels, { format: 'image/jpeg', quality: 88 }));
      } finally {
        await pixels.release();
      }
    } finally {
      await packer.release();
      await source.release();
      await fileIo.close(file);
    }
  }

  private connectionLabel(): string {
    switch (this.status) {
      case 'online': return '已连接';
      case 'pairing': return '等待关联';
      case 'connecting': return '连接中';
      case 'reconnecting': return '正在重连';
      case 'syncing': return '正在同步';
      case 'connection_retry': return 'WhatsApp 连接超时，正在重试';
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

  private resetChatSearch(): void {
    this.search = '';
    this.chatSearchVisible = false;
    this.chatSearchHandled = false;
  }

  private trackChatSearch(offset: number): void {
    if (this.chatSearchHandled || this.search.trim().length > 0) {
      return;
    }
    if ((!this.chatSearchVisible && offset >= CHAT_SEARCH_DRAG &&
      this.conversationScroller.currentOffset().yOffset <= 1) ||
      (this.chatSearchVisible && offset <= -CHAT_SEARCH_DRAG)) {
      this.chatSearchHandled = true;
      if (this.chatSearchVisible) {
        this.getUIContext().getFocusController().clearFocus();
      }
      this.chatSearchVisible = !this.chatSearchVisible;
    }
  }

  private applyColorMode(context: common.UIAbilityContext): void {
    const mode = this.appearanceTheme === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      this.appearanceTheme === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    context.getApplicationContext().setColorMode(mode);
  }

  private async loadAppearance(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const store = await preferences.getPreferences(context, 'chatAppearance');
      const theme = await store.get('theme', 'system');
      const legacy = await store.get('wallpaperColor', '');
      const previous = typeof legacy === 'string' ? legacy : '';
      const lightColor = await store.get('lightWallpaperColor', LIGHT_WALLPAPERS.includes(previous) ? previous : '');
      const darkColor = await store.get('darkWallpaperColor', DARK_WALLPAPERS.includes(previous) ? previous : '');
      const doodles = await store.get('wallpaperDoodles', true);
      const picture = await store.get('wallpaperPicture', false);
      this.appearanceTheme = typeof theme === 'string' ? theme : 'system';
      this.lightWallpaperColor = typeof lightColor === 'string' ? lightColor : '';
      this.darkWallpaperColor = typeof darkColor === 'string' ? darkColor : '';
      this.wallpaperDoodles = doodles === true;
      if (picture === true && await fileIo.access(context.filesDir + '/chat-wallpaper')) {
        this.wallpaperPicture = fileUri.getUriFromPath(context.filesDir + '/chat-wallpaper');
      }
      this.applyColorMode(context);
    } catch (_) {
      // An unavailable preferences store leaves the built-in defaults active.
    }
  }

  private async saveAppearance(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      this.applyColorMode(context);
      const store = await preferences.getPreferences(context, 'chatAppearance');
      await store.put('theme', this.appearanceTheme);
      await store.put('lightWallpaperColor', this.lightWallpaperColor);
      await store.put('darkWallpaperColor', this.darkWallpaperColor);
      await store.put('wallpaperDoodles', this.wallpaperDoodles);
      await store.put('wallpaperPicture', this.wallpaperPicture.length > 0);
      await store.flush();
    } catch (_) {
      this.feedback = '外观设置暂未保存。';
    }
  }

  private async selectWallpaper(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const path = context.filesDir + '/chat-wallpaper';
    const temporary = path + '.pending';
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const result = await new photoAccessHelper.PhotoViewPicker().select(options);
      if (result.photoUris.length === 0) {
        return;
      }
      const source = await fileIo.open(result.photoUris[0], fileIo.OpenMode.READ_ONLY);
      try {
        await fileIo.copyFile(source.fd, temporary);
      } finally {
        await fileIo.close(source);
      }
      await fileIo.rename(temporary, path);
      this.wallpaperPicture = fileUri.getUriFromPath(path);
      await this.saveAppearance();
    } catch (_) {
      this.feedback = '无法读取选中的背景图片。';
    } finally {
      void fileIo.unlink(temporary).catch(() => {});
    }
  }

  private bubbleFill(outgoing: boolean): ResourceColor {
    if (this.appearanceTheme === 'messages') {
      return outgoing ? $r('app.color.zap_messages_out') : $r('app.color.zap_messages_in');
    }
    return outgoing ? BUBBLE_OUT : BUBBLE_IN;
  }

  private chatBackdrop(): ResourceColor {
    const dark = this.appearanceTheme === 'dark' || (this.appearanceTheme !== 'light' &&
      this.systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    const color = dark ? this.darkWallpaperColor : this.lightWallpaperColor;
    if (color.length > 0) {
      return color;
    }
    if (this.appearanceTheme === 'dark') {
      return '#0B141A';
    }
    if (this.appearanceTheme === 'light') {
      return '#EFEAE2';
    }
    return this.appearanceTheme === 'messages' ? $r('app.color.zap_messages_canvas') : CHAT_CANVAS;
  }

  private tapAppearance(): void {
    this.feedback = '';
    this.panel = 'appearance';
  }

  private matchingChats(): ChatRow[] {
    const term = this.search.trim().toLowerCase();
    const custom = this.lists.find((list: ChatList): boolean => list.name === this.listFilter);
    return this.chats.filter((chat: ChatRow): boolean =>
      chat.archived === this.showArchived &&
      (this.showArchived || this.category === 0 ||
        (this.category === 1 && chat.unread > 0) ||
        (this.category === 2 && this.favorites.includes(chat.id)) ||
        (this.category === 3 && chat.id.endsWith('@g.us')) ||
        (this.category === 4 && (custom?.chats.includes(chat.id) ?? false))) &&
      (term.length === 0 || chat.title.toLowerCase().includes(term) || chat.preview.toLowerCase().includes(term)));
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

  private loadCachedAvatars(): void {
    const account = this.accountPhone || this.accountLid;
    if (this.avatarAccount === account) {
      return;
    }
    this.avatarAccount = account;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.avatarCache = new AvatarCache(context.cacheDir, account);
    this.cachedAvatars = this.avatarCache.load();
    this.avatarDownloads.clear();
  }

  private loadVisibleAvatar(): void {
    if (this.status !== 'online') {
      return;
    }
    const now = Date.now();
    for (const id of this.visibleAvatars) {
      if (this.cachedAvatars.has(id)) {
        continue;
      }
      const url = this.avatars.get(id);
      if (url !== undefined) {
        const cache = this.avatarCache;
        if (url && cache !== undefined && !this.avatarDownloads.has(id) && this.avatarDownloads.size < 4 &&
          now - (this.avatarRequested.get(id) ?? 0) > 500) {
          this.avatarDownloads.add(id);
          this.avatarRequested.set(id, now + 60000);
          void cache.store(id, url).then((path: string) => {
            if (this.avatarCache === cache) {
              this.avatarDownloads.delete(id);
              if (path) {
                this.cachedAvatars.set(id, path);
              }
            }
          });
        }
      } else if (now - (this.avatarRequested.get(id) ?? 0) > 3500 && native.loadAvatar(id)) {
        this.avatarRequested.set(id, now);
      }
    }
  }

  private avatarSource(id: string): string {
    return this.cachedAvatars.get(id) ?? this.avatars.get(id) ?? '';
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
      if (this.avatarSource(id).length > 0) {
        Image(this.avatarSource(id))
          .width('100%').height('100%').objectFit(ImageFit.Cover).borderRadius(size / 2);
      }
    }.width(size).height(size).borderRadius(size / 2).clip(true).backgroundColor(AVATAR_BG)
      .accessibilityLevel('no')
      .onAppear(() => {
        if (id.length > 0) {
          this.visibleAvatars.add(id);
        }
      })
      .onDisAppear(() => { this.visibleAvatars.delete(id); });
  }

  @Builder
  private delivery(stage: number) {
    Image(stage >= 3 ? $r('app.media.delivery_ticks_read')
      : stage === 2 ? $r('app.media.delivery_ticks') : $r('app.media.delivery_tick'))
      .width(stage >= 2 ? 19 : 15).height(15).objectFit(ImageFit.Contain)
      .accessibilityLevel('yes')
      .accessibilityText(stage >= 3 ? '已读' : stage === 2 ? '已送达' :
        stage === 1 ? '已发送' : '已同步，送达回执未同步');
  }

  private compactMessage(message: ChatMessage): boolean {
    if (message.text.includes('\n') || this.conversationWidth <= 0 || message.timestamp <= 0) {
      return false;
    }
    const context = this.getUIContext();
    const textWidth = context.px2vp(context.getMeasureUtils().measureText({
      textContent: message.text, fontSize: 16
    }));
    const group = !message.outgoing && message.chat.endsWith('@g.us');
    return textWidth + (message.outgoing ? 80 : 58) + (message.editedAt > 0 ? 31 : 0) <
      (this.conversationWidth - (group ? 66 : 30)) * (group ? 0.76 : 0.83);
  }

  @Builder
  private bubbleMetadata(message: ChatMessage) {
    Row({ space: 3 }) {
      if (message.editedAt > 0) {
        Text('已编辑').fontSize(10).fontColor(BUBBLE_META).maxLines(1);
      }
      if (message.timestamp > 0) {
        Text(messageClock(message.timestamp)).fontSize(11).fontColor(BUBBLE_META).maxLines(1);
      }
      if (message.outgoing) {
        Row() { this.delivery(message.delivery); }.onClick(() => { this.receiptInfo = message; });
      }
    }.alignItems(VerticalAlign.Center);
  }

  @Builder
  private bubbleText(message: ChatMessage) {
    Text(message.text).fontSize(16).fontColor(this.appearanceTheme === 'messages'
      ? message.outgoing ? $r('app.color.zap_messages_ink') : $r('app.color.zap_messages_text')
      : BUBBLE_TEXT);
  }

  @Builder
  private header() {
    this.titleBar(() => { this.chatHeaderContent(); }, 58);
  }

  private showCallUnavailable(kind: string): void {
    this.getUIContext().getPromptAction().showToast({ message: '鸿蒙版暂不支持发起' + kind + '通话' });
  }

  @Builder
  private chatHeaderContent() {
    Row({ space: 7 }) {
      if (this.selected.length > 0) {
        this.iconButton($r('sys.symbol.chevron_left'),
          this.showingInfo || this.receiptInfo !== null ? '返回消息' : '返回会话列表', () => {
            if (this.receiptInfo !== null) {
              this.receiptInfo = null;
            } else if (this.showingInfo) {
              this.showingInfo = false;
            } else {
              this.closeChat();
            }
          });
        Button({ type: ButtonType.Capsule }) {
          Row({ space: 7 }) {
            this.avatar(this.title, 31, this.selected);
            Column({ space: 1 }) {
              Text(this.title).fontSize(15).fontWeight(FontWeight.Bold)
                .fontColor(GLASS_AVAILABLE ? $r('sys.color.font_primary') : BUBBLE_TEXT)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              Text(this.status !== 'online' ? this.connectionLabel() : this.selected.endsWith('@g.us') ? '群聊' : '会话信息')
                .fontSize(11).fontColor(BUBBLE_META).maxLines(1);
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          }.padding({ left: 4, right: 11 });
        }.height(40).layoutWeight(1).borderRadius(20).clip(true).attributeModifier(this.headerMaterial)
          .onClick(() => this.openChatInfo()).accessibilityText(this.title + '，会话信息');
        if (this.receiptInfo === null && !this.showingInfo &&
          this.selected !== this.accountPhone && this.selected !== this.accountLid) {
          this.iconButton($r('sys.symbol.video'), '视频通话', () => this.showCallUnavailable('视频'));
          this.iconButton($r('sys.symbol.phone'), '语音通话', () => this.showCallUnavailable('语音'));
        }
      } else {
        Text('WhatsAqq').fontSize(23).fontWeight(FontWeight.Bold).fontColor(INK);
      }
    }.width('100%').padding({ left: 14, right: 16, top: 9, bottom: 9 });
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
  private titleBar(content: CustomBuilder, height: number = 40) {
    Navigation() {
    }.mode(NavigationMode.Stack)
      .title({ builder: content, height: height }, { backgroundColor: Color.Transparent })
      .hideBackButton(true).hideToolBar(true).backgroundColor(Color.Transparent)
      .width('100%').height(height);
  }

  @Builder
  private iconButton(icon: Resource | null, label: string, action: () => void, primary: boolean = false) {
    Button({ type: ButtonType.Circle }) {
      if (icon === null) {
        Row({ space: 3 }) {
          ForEach([0, 1, 2], (_dot: number) => {
            Circle({ width: 3.5, height: 3.5 }).fill(GLASS_AVAILABLE ? $r('sys.color.font_primary') : INK);
          });
        }
      } else {
        SymbolGlyph(icon).fontSize(21).fontColor([primary ? '#FFFFFF'
          : GLASS_AVAILABLE ? $r('sys.color.font_primary') : INK]);
      }
    }.width(40).height(40).borderRadius(20).clip(true).attributeModifier(primary ? this.primaryHeaderMaterial : this.headerMaterial)
      .accessibilityText(label).onClick(action);
  }

  @Builder
  private chip(label: string, selected: boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule }).height(34).fontSize(13)
      .fontWeight(selected ? FontWeight.Bold : FontWeight.Medium)
      .padding({ left: 14, right: 14 }).fontColor(selected ? INK : MUTED)
      .backgroundColor(selected ? MINT : PAPER).onClick(action);
  }

  @Builder
  private archivedRow() {
    Row({ space: 12 }) {
      SymbolGlyph($r('sys.symbol.archivebox')).fontSize(20).fontColor([MUTED]);
      Text('已归档').fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium).layoutWeight(1);
      Text(this.chats.filter((chat: ChatRow): boolean => chat.archived).length.toString())
        .fontSize(13).fontColor(MUTED);
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([MUTED]);
    }.width('100%').height(48).padding({ left: 14, right: 12 })
      .onClick(() => {
        this.showArchived = true;
        this.resetChatSearch();
      });
  }

  @Builder
  private conversationListActions() {
    Row({ space: 10 }) {
      if (this.showArchived) {
        this.iconButton($r('sys.symbol.chevron_left'), '返回全部会话', () => {
          this.showArchived = false;
          this.resetChatSearch();
        });
      } else {
        this.iconButton(null, '会话菜单', () => { this.panel = 'chat-menu'; });
        Blank();
        this.iconButton($r('sys.symbol.camera'), '相机', () => { void this.takePhoto(); });
        this.iconButton($r('sys.symbol.plus'), '新对话', () => this.beginCompose(), true);
      }
    }.width('100%');
  }

  @Builder
  private conversationList() {
    Stack({ alignContent: Alignment.Top }) {
      List({ scroller: this.conversationScroller }) {
        ListItem() {
          Column({ space: 12 }) {
            this.pageHeading(this.showArchived ? '已归档' : '会话',
              this.status === 'connecting' && this.localReady ? '' :
                this.status !== 'online' ? this.connectionLabel() : this.historyBackfill > 0 ? '同步历史中' : '');
            if (this.historyWriteFailed) {
              Text('最新会话暂未写入本机。').fontSize(13).fontColor('#855324');
            }
            if (this.chatSearchVisible) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([MUTED]);
                TextInput({ placeholder: '搜索会话', text: this.search })
                  .type(InputType.Normal).layoutWeight(1).height(42).fontSize(15)
                  .padding({ left: 0, right: 10 })
                  .fontColor(INK).placeholderColor(MUTED).backgroundColor(Color.Transparent)
                  .onChange((value: string) => this.search = value);
              }.width('100%').height(44).padding({ left: 14 }).backgroundColor(PAPER).borderRadius(22);
            }
            if (!this.showArchived) {
              Scroll() {
                Row({ space: 7 }) {
                  this.chip('全部', this.category === 0, () => this.pickCategory(0));
                  this.chip('未读', this.category === 1, () => this.pickCategory(1));
                  this.chip('收藏', this.category === 2, () => this.pickCategory(2));
                  this.chip('群组', this.category === 3, () => this.pickCategory(3));
                  ForEach(this.lists, (list: ChatList) => {
                    this.chip(list.name, this.category === 4 && this.listFilter === list.name,
                      () => this.pickCategory(4, list.name));
                  }, (list: ChatList): string => list.name);
                  this.chip('＋', false, () => this.startLists());
                }
              }.width('100%').align(Alignment.Start)
                .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off);
            }
          }.alignItems(HorizontalAlign.Start).width('100%')
            .padding({ left: HOME_INSET - 8, right: HOME_INSET - 8, top: 3, bottom: 8 });
        }
        if (!this.showArchived && this.category === 0 && this.search.length === 0 &&
          this.chats.some((chat: ChatRow): boolean => chat.archived)) {
          ListItem() { this.archivedRow(); }
        }
        ForEach(this.matchingChats(), (chat: ChatRow) => {
          ListItem() {
            Row({ space: 12 }) {
              this.avatar(chat.title, 48, chat.id);
              Column({ space: 4 }) {
                Row({ space: 8 }) {
                  Text(chat.title).layoutWeight(1).fontSize(16).fontWeight(FontWeight.Bold)
                    .fontColor(INK).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(conversationTime(chat.timestamp)).fontSize(12).fontColor(chat.unread > 0 ? READ_TICK : MUTED);
                }.width('100%');
                Row({ space: 8 }) {
                  if (chat.previewOutgoing) {
                    this.delivery(chat.previewDelivery);
                  }
                  Text(chat.preview).fontSize(14).fontColor(MUTED).layoutWeight(1).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (chat.unread > 0) {
                    Text(chat.unread.toString()).fontSize(11).fontColor(WHITE).fontWeight(FontWeight.Bold)
                      .height(20).constraintSize({ minWidth: 20 }).padding({ left: 5, right: 5 })
                      .textAlign(TextAlign.Center).backgroundColor(INK).borderRadius(10)
                      .accessibilityText(chat.unread.toString() + ' 条未读消息');
                  }
                }.width('100%');
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            }.width('100%').constraintSize({ minHeight: 68 })
              .padding({ top: 10, bottom: 10, left: 10, right: 10 })
              .backgroundColor(WHITE).onClick(() => this.openChat(chat));
          }
        }, (chat: ChatRow): string => JSON.stringify([chat.id, chat.title, chat.timestamp, chat.preview, chat.previewOutgoing, chat.previewDelivery, chat.unread]));
        if (this.matchingChats().length === 0) {
          ListItem() {
            Text(this.search.trim().length > 0 ? '没有匹配的会话' :
              this.category === 1 ? '没有未读会话' : this.category === 2 ? '没有收藏会话' : '暂无会话')
              .width('100%').textAlign(TextAlign.Center).fontSize(15).fontColor(MUTED).padding(26);
          }
        }
      }.height('100%').width('100%').padding({ left: 8, right: 8 })
        .contentStartOffset(HOME_ACTION_HEIGHT + this.topInset())
        .onDidScroll(() => this.updateCompactTitle(3, this.conversationScroller))
        .contentEndOffset(deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API ? 80 + this.bottomInset() : 0)
        .divider({ strokeWidth: '1px', color: ROW_SEPARATOR, startMargin: 66, endMargin: 12 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: CHAT_SEARCH_DRAG })
          .onActionStart((event: GestureEvent) => {
            this.chatSearchHandled = false;
            this.trackChatSearch(event.offsetY);
          })
          .onActionUpdate((event: GestureEvent) => this.trackChatSearch(event.offsetY)));
      this.homeActions(() => { this.conversationListActions(); }, this.showArchived ? '已归档' : '会话', 3);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  private topInset(): number {
    return this.getUIContext().px2vp(this.systemTop);
  }

  private bottomInset(): number {
    return this.getUIContext().px2vp(this.systemBottom);
  }

  private updateCompactTitle(index: number, scroller: Scroller): void {
    const compact = scroller.currentOffset().yOffset >= COMPACT_TITLE_OFFSET;
    if (this.compactTitle[index] !== compact) {
      this.compactTitle[index] = compact;
    }
  }

  @Builder
  private homeActions(content: CustomBuilder, title: string, index: number) {
    Stack() {
      this.titleBar(content);
      if (this.compactTitle[index]) {
        Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
          .textShadow({ radius: 2, color: WHITE })
          .hitTestBehavior(HitTestMode.None);
      }
    }.width('100%').height(HOME_ACTION_HEIGHT + this.topInset())
      .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP + this.topInset() })
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
      .hitTestBehavior(HitTestMode.Transparent);
  }

  @Builder
  private pageHeading(title: string, detail: string = '') {
    Row({ space: 10 }) {
      Text(title).layoutWeight(1).fontSize(32).fontWeight(FontWeight.Bold).fontColor(INK);
      if (detail.length > 0) {
        Text(detail).fontSize(12).fontColor(MUTED);
      }
    }.width('100%').alignItems(VerticalAlign.Bottom);
  }

  @Builder
  private sectionTitle(title: string) {
    Text(title).fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK)
      .width('100%').padding({ top: 8, bottom: 2 });
  }

  @Builder
  private menuRow(icon: Resource, title: string, action: () => void) {
    Row({ space: 12 }) {
      SymbolGlyph(icon).fontSize(21).fontColor([INK]);
      Text(title).fontSize(16).fontColor(INK).layoutWeight(1);
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([MUTED]);
    }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 14, right: 14 }).onClick(action);
  }

  @Builder
  private directoryState(state: string, empty: string, retry: () => void) {
    if (state === 'loading') {
      LoadingProgress().width(24).height(24).color(INK).accessibilityText('正在同步');
    } else {
      Text(state === 'failed' ? '暂时无法加载' : state === 'idle' ? '连接后同步' : empty)
        .fontSize(15).fontColor(MUTED).width('100%');
      if (state === 'failed') {
        this.chip('重试', false, retry);
      }
    }
  }

  @Builder
  private updatesPageActions() {
    Row() {
      this.iconButton(null, '动态菜单', () => { this.panel = 'updates-menu'; });
      Blank();
    }.width('100%');
  }

  private latestStatuses(): StatusEntry[] {
    const seen = new Set<string>();
    return [...this.statuses].sort((first, second) => second.timestamp - first.timestamp).filter((status): boolean => {
      if (seen.has(status.author)) {
        return false;
      }
      seen.add(status.author);
      return true;
    });
  }

  private openStatus(status: StatusEntry): void {
    this.selectedStatus = status;
    this.panel = 'status';
  }

  @Builder
  private updatesPage() {
    Stack({ alignContent: Alignment.Top }) {
      Scroll(this.updatesScroller) {
        Column({ space: 13 }) {
          this.pageHeading('动态');
          this.sectionTitle('状态');
          Scroll() {
            Row({ space: 10 }) {
              Column({ space: 9 }) {
                this.avatar(this.accountName || 'WA', 40, this.accountPhone || this.accountLid);
                Blank();
                Text('我的状态').fontSize(13).fontColor(INK).fontWeight(FontWeight.Medium);
              }.alignItems(HorizontalAlign.Start).width(94).height(124)
                .padding(10).borderRadius(18).backgroundColor(PAPER)
                .onClick(() => {
                  const own = this.latestStatuses().find((status: StatusEntry): boolean =>
                    status.author === this.accountPhone || status.author === this.accountLid);
                  if (own !== undefined) {
                    this.openStatus(own);
                  }
                });
              ForEach(this.latestStatuses().filter((status: StatusEntry): boolean =>
                status.author !== this.accountPhone && status.author !== this.accountLid), (status: StatusEntry) => {
                Column({ space: 9 }) {
                  this.avatar(status.sender || this.callTitle(status.author), 40, status.author);
                  Blank();
                  Text(status.sender || this.callTitle(status.author)).fontSize(13).fontColor(INK)
                    .fontWeight(FontWeight.Medium).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
                }.alignItems(HorizontalAlign.Start).width(94).height(124)
                  .padding(10).borderRadius(18).backgroundColor(PAPER)
                  .onClick(() => this.openStatus(status));
              }, (status: StatusEntry): string => status.author + status.id);
            }
          }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off);
          Divider().strokeWidth('1px').color(ROW_SEPARATOR).margin({ top: 8 });
          this.sectionTitle('频道');
          if (this.channels.length === 0) {
            this.directoryState(this.channelsState, '尚未关注频道', () => this.loadActiveTab(true, 0));
          }
          ForEach(this.channels, (channel: DirectoryEntry) => {
            Row({ space: 11 }) {
              this.avatar(channel.title, 42, channel.id);
              Column({ space: 4 }) {
                Text(channel.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK);
                if (channel.subtitle.length > 0) {
                  Text(channel.subtitle).fontSize(13).fontColor(MUTED).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            }.width('100%').padding({ top: 6, bottom: 6 });
            Divider().strokeWidth('1px').color(ROW_SEPARATOR).margin({ left: 53 });
          }, (channel: DirectoryEntry): string => channel.id);
        }.alignItems(HorizontalAlign.Start).width('100%')
          .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_ACTION_HEIGHT + this.topInset() + 3, bottom: 95 + this.bottomInset() });
      }.width('100%').height('100%').scrollBar(BarState.Off)
        .onDidScroll(() => this.updateCompactTitle(0, this.updatesScroller));
      this.homeActions(() => { this.updatesPageActions(); }, '动态', 0);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private callsPageActions() {
    Row() {
      this.iconButton(null, '通话菜单', () => { this.panel = 'calls-menu'; });
      Blank();
    }.width('100%');
  }

  @Builder
  private callsPage() {
    Stack({ alignContent: Alignment.Top }) {
      List({ scroller: this.callsScroller }) {
        ListItem() {
          Column({ space: 12 }) {
            this.pageHeading('通话');
            Row({ space: 8 }) {
              this.chip('全部', !this.missedOnly && !this.favoriteCallsOnly, () => {
                this.missedOnly = false;
                this.favoriteCallsOnly = false;
              });
              this.chip('未接', this.missedOnly, () => {
                this.missedOnly = true;
                this.favoriteCallsOnly = false;
              });
              this.chip('收藏', this.favoriteCallsOnly, () => {
                this.missedOnly = false;
                this.favoriteCallsOnly = true;
                this.loadFavorites();
              });
            }.width('100%');
            this.sectionTitle('最近通话');
          }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: HOME_INSET - 8, right: HOME_INSET - 8, top: 3 });
        }
        ForEach(this.matchingCalls(),
          (call: CallEntry) => {
            ListItem() {
              Row({ space: 12 }) {
                this.avatar(this.callTitle(call.chat), 42, call.chat);
                Column({ space: 5 }) {
                  Text(this.callTitle(call.chat)).fontSize(16).fontWeight(FontWeight.Medium)
                    .fontColor(call.direction === 'missed' ? '#9F4039' : INK)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(this.callKind(call)).fontSize(13).fontColor(MUTED);
                }.alignItems(HorizontalAlign.Start).layoutWeight(1);
                Text(conversationTime(call.timestamp)).fontSize(12).fontColor(MUTED);
                SymbolGlyph($r('sys.symbol.info_circle')).fontSize(21).fontColor([INK]);
              }.width('100%').padding({ top: 10, bottom: 10, left: 10, right: 10 })
                .onClick(() => {
                  this.selectedCall = call;
                  this.panel = 'call';
                });
            }
          }, (call: CallEntry): string => JSON.stringify([call.id, call.direction, call.duration]));
        if (this.matchingCalls().length === 0) {
          ListItem() {
            Text(this.callsState === 'loading' ? '正在同步通话记录' : this.callsState === 'failed' ? '通话记录同步失败'
              : this.missedOnly ? '暂无未接记录' : this.favoriteCallsOnly ? '暂无收藏联系人的通话记录'
              : '当前关联未收到通话记录')
              .fontSize(15).fontColor(MUTED).width('100%').textAlign(TextAlign.Center).padding(25);
          }
        }
      }.height('100%').width('100%').padding({ left: 8, right: 8 })
        .contentStartOffset(HOME_ACTION_HEIGHT + this.topInset())
        .onDidScroll(() => this.updateCompactTitle(1, this.callsScroller))
        .contentEndOffset(deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API ? 80 + this.bottomInset() : 0)
        .divider({ strokeWidth: '1px', color: ROW_SEPARATOR, startMargin: 62, endMargin: 12 }).scrollBar(BarState.Off);
      this.homeActions(() => { this.callsPageActions(); }, '通话', 1);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private communitiesPageActions() {
    Row() {
      Blank();
      this.iconButton($r('sys.symbol.plus'), '新建社群', () => this.startCommunity());
    }.width('100%');
  }

  @Builder
  private communitiesPage() {
    Stack({ alignContent: Alignment.Top }) {
      Scroll(this.communitiesScroller) {
        Column({ space: 16 }) {
          this.pageHeading('社群');
          this.menuRow($r('sys.symbol.plus'), '新建社群', () => this.startCommunity());
          Divider().strokeWidth('1px').color(ROW_SEPARATOR).margin({ left: 48 });
          if (this.communities.length === 0) {
            this.directoryState(this.communitiesState, '暂无社群', () => this.loadActiveTab(true, 2));
          }
          ForEach(this.communities, (community: DirectoryEntry) => {
            Row({ space: 12 }) {
              this.avatar(community.title, 42, community.id);
              Column({ space: 4 }) {
                Text(community.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK);
                if (community.subtitle.length > 0) {
                  Text(community.subtitle).fontSize(13).fontColor(MUTED);
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            }.width('100%').padding({ top: 6, bottom: 6 });
            Divider().strokeWidth('1px').color(ROW_SEPARATOR).margin({ left: 54 });
          }, (community: DirectoryEntry): string => community.id);
        }.alignItems(HorizontalAlign.Start).width('100%')
          .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_ACTION_HEIGHT + this.topInset() + 3, bottom: 95 + this.bottomInset() });
      }.width('100%').height('100%').scrollBar(BarState.Off)
        .onDidScroll(() => this.updateCompactTitle(2, this.communitiesScroller));
      this.homeActions(() => { this.communitiesPageActions(); }, '社群', 2);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private profileActions() {
    Row({ space: 8 }) {
      this.iconButton($r('sys.symbol.magnifyingglass'), '搜索设置', () => {
        this.settingsQuery = '';
        this.panel = 'settings-search';
      });
      Blank();
      if (this.accountPhone.length > 0) {
        this.iconButton($r('sys.symbol.qrcode'), '联系二维码', () => { this.panel = 'contact-qr'; });
      }
      this.iconButton($r('sys.symbol.square_and_pencil'), '编辑资料', () => {
        this.profileName = this.accountName;
        this.profileSaveState = 'idle';
        this.panel = 'profile-edit';
      });
    }.width('100%');
  }

  @Builder
  private profile() {
    Stack({ alignContent: Alignment.Top }) {
      Scroll(this.profileScroller) {
        Column({ space: 18 }) {
          this.pageHeading('我的');
          Column({ space: 12 }) {
            this.avatar(this.accountName || 'WA', 84, this.accountPhone || this.accountLid);
            Text(this.accountName || 'WhatsApp 账号').fontSize(27).fontWeight(FontWeight.Bold).fontColor(INK)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.accountPhone.length > 0) {
              Text('+' + this.accountPhone.split('@')[0]).fontSize(14).fontColor(MUTED);
            }
          }.width('100%').padding({ top: 6, bottom: 12 });
          Column() {
            this.menuRow($r('sys.symbol.archivebox'), '分类列表', () => this.startLists());
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.message'), '已归档会话', () => {
              this.showArchived = true;
              this.resetChatSearch();
              this.tabController.changeIndex(3);
            });
          }.width('100%').backgroundColor(WHITE).borderRadius(18);
          Column() {
            this.menuRow($r('sys.symbol.person'), '账号', () => { this.panel = 'account'; });
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.link'), '设备关联', () => { this.panel = 'devices'; });
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.gearshape'), '聊天外观', () => this.tapAppearance());
          }.width('100%').backgroundColor(WHITE).borderRadius(18);
        }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_ACTION_HEIGHT + this.topInset() + 3, bottom: 95 + this.bottomInset() });
      }.width('100%').height('100%').scrollBar(BarState.Off)
        .onDidScroll(() => this.updateCompactTitle(4, this.profileScroller));
      this.homeActions(() => { this.profileActions(); }, '我的', 4);
    }.width('100%').height('100%').backgroundColor(PAPER);
  }

  @Builder
  private deviceSettings() {
    Column({ space: 14 }) {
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
    }.alignItems(HorizontalAlign.Start).width('100%').padding(18);
  }

  @Builder
  private tabLabel(label: string, icon: Resource, index: number) {
    Column({ space: 2 }) {
      if (index === 4) {
        this.avatar(this.accountName || 'WA', 23, this.accountPhone || this.accountLid);
      } else {
        SymbolGlyph(icon).fontSize(22)
          .fontColor([this.tab === index ? $r('sys.color.brand') : $r('sys.color.font_primary')]);
      }
      Text(label).fontSize(12).fontWeight(FontWeight.Medium)
        .fontColor(this.tab === index ? $r('sys.color.brand') : $r('sys.color.font_primary'));
    }.width('100%').height('100%').justifyContent(FlexAlign.Center).accessibilityText(label);
  }

  @Builder
  private homeTabs() {
    Tabs({ barPosition: BarPosition.End, index: 3, controller: this.tabController }) {
      TabContent() { this.updatesPage(); }
        .tabBar(this.tabLabel('动态', $r('sys.symbol.clock'), 0))
        .onWillShow(() => this.loadActiveTab(false, 0));
      TabContent() { this.callsPage(); }
        .tabBar(this.tabLabel('通话', $r('sys.symbol.phone'), 1))
        .onWillShow(() => this.loadActiveTab(false, 1));
      TabContent() { this.communitiesPage(); }
        .tabBar(this.tabLabel('社群', $r('sys.symbol.person_2'), 2))
        .onWillShow(() => this.loadActiveTab(false, 2));
      TabContent() { this.conversationList(); }
        .tabBar(this.tabLabel('会话', $r('sys.symbol.message'), 3));
      TabContent() { this.profile(); }
        .tabBar(this.tabLabel('我的', $r('sys.symbol.person'), 4));
    }.layoutWeight(1).width('100%').vertical(false).barHeight(59).attributeModifier(new PhoneTabMaterial(this.bottomInset()))
      .onChange((index: number) => {
        this.tab = index;
        this.loadActiveTab(false, index);
      });
  }

  @Builder
  private composeTitle() {
    Row({ space: 10 }) {
      this.iconButton($r('sys.symbol.xmark'), '关闭新对话', () => this.closePanel());
      Text(this.composeMode === 'group' ? '新建群聊' : this.composeMode === 'contact' ? '新联系人' : '新对话')
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1);
    }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET });
  }

  @Builder
  private composeSearchBox() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([MUTED]);
      TextInput({ placeholder: '搜索姓名或号码', text: this.composeSearch })
        .fontSize(15).padding(0).backgroundColor(Color.Transparent).layoutWeight(1)
        .onChange((value: string) => { this.composeSearch = value; });
    }.width('100%').height(43).padding({ left: 13, right: 12 }).borderRadius(22).backgroundColor(PAPER);
  }

  @Builder
  private recipient(title: string, id: string, action: () => void, marked: boolean = false) {
    Row({ space: 11 }) {
      this.avatar(title, 38, id);
      Text(title).fontSize(16).fontColor(INK).layoutWeight(1).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
      if (marked) {
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([READ_TICK]);
      }
    }.width('100%').height(54).onClick(action);
    Divider().strokeWidth('1px').color(ROW_SEPARATOR).margin({ left: 49 });
  }

  @Builder
  private composePage() {
    Column({ space: 8 }) {
      if (this.photoPath.length > 0 && this.photoChat.length === 0) {
        Image(fileUri.getUriFromPath(this.photoPath)).width('100%').height(100).objectFit(ImageFit.Contain)
          .accessibilityText('待发送照片');
        Text('选择照片接收人').fontSize(14).fontColor(MUTED);
      }
      if (this.composeMode === 'directory') {
        this.composeSearchBox();
        if (this.composeSearch.trim().length === 0) {
          this.menuRow($r('sys.symbol.person_2'), '新建群聊', () => { this.composeMode = 'group'; });
          this.menuRow($r('sys.symbol.person'), '新联系人', () => { this.composeMode = 'contact'; });
          Divider().color(LINE);
        }
        if (/^[+0-9][+0-9 ()-]{6,20}$/.test(this.composeSearch.trim())) {
          this.menuRow($r('sys.symbol.message'), '向此号码发消息', () => this.findContact(this.composeSearch));
        }
        this.sectionTitle('联系人');
        if (this.accountPhone.length > 0 && this.contactMatches(this.accountName + ' 给自己发消息', this.accountPhone)) {
          this.recipient((this.accountName || '给自己发消息') + '（你）', this.accountPhone,
            () => this.findContact(this.accountPhone.split('@')[0]));
        }
        ForEach(this.contacts.filter((contact: DirectoryEntry): boolean =>
          contact.id !== this.accountPhone && contact.id !== this.accountLid &&
          this.contactMatches(contact.title, contact.id)), (contact: DirectoryEntry) => {
          this.recipient(contact.title, contact.id, () => {
            const chat = this.chats.find((row: ChatRow): boolean => row.id === contact.id);
            if (chat !== undefined) {
              this.panel = '';
              this.openChat(chat);
            } else {
              this.findContact(contact.id.split('@')[0]);
            }
          });
        }, (contact: DirectoryEntry): string => contact.id);
        this.sectionTitle('会话');
        ForEach(this.chats.filter((chat: ChatRow): boolean =>
          chat.id !== this.accountPhone && chat.id !== this.accountLid && this.contactMatches(chat.title, chat.id) &&
          !this.contacts.some((contact: DirectoryEntry): boolean => contact.id === chat.id)), (chat: ChatRow) => {
          this.recipient(chat.title, chat.id, () => {
            this.panel = '';
            this.openChat(chat);
          });
        }, (chat: ChatRow): string => chat.id);
      } else {
        this.chip('返回联系人列表', false, () => {
          this.composeMode = 'directory';
          this.composeState = 'idle';
        });
        TextInput({ placeholder: this.composeMode === 'group' ? '群聊名称' : '联系人姓名', text: this.composeName })
          .height(43).maxLength(100).borderRadius(22).backgroundColor(PAPER)
          .onChange((value: string) => { this.composeName = value; });
        if (this.composeMode === 'group') {
          this.composeSearchBox();
          this.sectionTitle('选择群成员');
        } else {
          TextInput({ placeholder: '手机号码（含国际区号）', text: this.composeNumber }).type(InputType.PhoneNumber)
            .height(43).borderRadius(22).backgroundColor(PAPER)
            .onChange((value: string) => { this.composeNumber = value; });
        }
        Button(this.composeMode === 'group' ? '创建群聊' : '保存联系人', { type: ButtonType.Capsule })
          .height(42).backgroundColor(INK).fontColor(WHITE)
          .enabled(this.status === 'online' && this.composeState !== 'loading' && this.composeName.trim().length > 0 &&
            (this.composeMode === 'group' ? this.composeMembers.length > 0 : this.composeNumber.trim().length > 0))
          .onClick(() => this.submitCompose());
        if (this.composeMode === 'group') {
          ForEach(this.contacts.filter((contact: DirectoryEntry): boolean =>
            contact.id !== this.accountPhone && contact.id !== this.accountLid &&
            this.contactMatches(contact.title, contact.id)), (contact: DirectoryEntry) => {
            this.recipient(contact.title, contact.id, () => {
              this.composeMembers = this.composeMembers.includes(contact.id)
                ? this.composeMembers.filter((id: string): boolean => id !== contact.id) :
                  [...this.composeMembers, contact.id];
            }, this.composeMembers.includes(contact.id));
          }, (contact: DirectoryEntry): string => contact.id);
        }
      }
    }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET, bottom: 16 })
      .alignItems(HorizontalAlign.Start);
  }

  @Builder
  private composeSheet() {
    Column({ space: 7 }) {
      this.titleBar(() => { this.composeTitle(); }, 48);
      if (this.composeState !== 'idle' && this.composeState !== 'ready') {
        Text(this.composeState === 'loading' ? '正在处理' : this.composeState === 'invalid' ? '请输入含国际区号的手机号' :
          this.composeState === 'not_found' ? '这个号码未注册 WhatsApp' : '操作未确认，请检查连接或号码')
          .fontSize(14).fontColor(MUTED).padding({ left: HOME_INSET, right: HOME_INSET });
      }
      Scroll() { this.composePage(); }.width('100%').layoutWeight(1).scrollBar(BarState.Off);
    }.width('100%').height('100%');
  }

  @Builder
  private listsPage() {
    Column({ space: 12 }) {
      if (this.lists.length > 0) {
        Scroll() {
          Row({ space: 7 }) {
            ForEach(this.lists, (list: ChatList) => {
              this.chip(list.name, this.listName === list.name, () => this.startLists(list.name));
            }, (list: ChatList): string => list.name);
            this.chip('新分类', false, () => this.startLists());
          }
        }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off);
      }
      TextInput({ placeholder: '分类名称', text: this.listName }).maxLength(32)
        .backgroundColor(PAPER).borderRadius(22)
        .onChange((value: string) => { this.listName = value; });
      Button('保存分类', { type: ButtonType.Capsule }).height(41).backgroundColor(INK)
        .enabled(this.listName.trim().length > 0 && this.listMembers.length > 0)
        .onClick(() => this.saveChatList());
      if (this.lists.some((list: ChatList): boolean => list.name === this.listName)) {
        this.chip('移除本机分类', false, () => {
          if (native.shellAction('list-remove', this.listName)) {
            this.startLists();
            this.pickCategory(0);
          }
        });
      }
      this.sectionTitle('选择会话');
      ForEach(this.chats, (chat: ChatRow) => {
        Row({ space: 12 }) {
          this.avatar(chat.title, 36, chat.id);
          Text(chat.title).fontSize(15).fontColor(INK).layoutWeight(1);
          Checkbox({ name: chat.id }).select(this.listMembers.includes(chat.id))
            .onChange(() => this.chooseListMember(chat.id));
        }.width('100%').constraintSize({ minHeight: 48 });
      }, (chat: ChatRow): string => chat.id);
    }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
  }

  private panelTitle(): string {
    switch (this.panel) {
      case 'compose': return '新对话';
      case 'community-new': return '新建社群';
      case 'lists': return '分类列表';
      case 'devices': return '设备关联';
      case 'account': return '账号';
      case 'appearance': return '聊天外观';
      case 'settings-search': return '搜索设置';
      case 'contact-qr': return '联系二维码';
      case 'profile-edit': return '编辑资料';
      case 'camera': return '相机';
      case 'call': return '通话信息';
      case 'status': return '状态';
      case 'chat-menu': return '会话菜单';
      case 'calls-menu': return '通话菜单';
      default: return '动态菜单';
    }
  }

  @Builder
  private wallpaperPalette(colors: string[], title: string, dark: boolean) {
    this.sectionTitle(title);
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
      ForEach(colors, (color: string) => {
        Button({ type: ButtonType.Circle }) {
          if ((dark ? this.darkWallpaperColor : this.lightWallpaperColor) === color && this.wallpaperPicture.length === 0) {
            Text('✓').fontSize(18).fontColor('#FFFFFF').textShadow({ radius: 4, color: '#242424' });
          }
        }.width(38).height(38).margin({ right: 8, bottom: 8 }).backgroundColor(color)
          .border({ width: 1, color: LINE }).accessibilityText('背景颜色 ' + color)
          .onClick(() => {
            this.wallpaperPicture = '';
            if (dark) {
              this.darkWallpaperColor = color;
            } else {
              this.lightWallpaperColor = color;
            }
            void this.saveAppearance();
          });
      }, (color: string): string => color);
    }.width('100%');
  }

  @Builder
  private appearancePage() {
    Column({ space: 12 }) {
      this.sectionTitle('主题模式');
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        this.chip('跟随系统', this.appearanceTheme === 'system', () => { this.appearanceTheme = 'system'; void this.saveAppearance(); });
        this.chip('浅色', this.appearanceTheme === 'light', () => { this.appearanceTheme = 'light'; void this.saveAppearance(); });
        this.chip('深色', this.appearanceTheme === 'dark', () => { this.appearanceTheme = 'dark'; void this.saveAppearance(); });
        this.chip('Messages', this.appearanceTheme === 'messages', () => { this.appearanceTheme = 'messages'; void this.saveAppearance(); });
      }.width('100%');
      this.sectionTitle('聊天背景');
      Row({ space: 10 }) {
        this.chip('主题默认', this.lightWallpaperColor.length === 0 && this.darkWallpaperColor.length === 0 && this.wallpaperPicture.length === 0, () => {
          this.lightWallpaperColor = '';
          this.darkWallpaperColor = '';
          this.wallpaperPicture = '';
          void this.saveAppearance();
        });
        this.chip('选照片', this.wallpaperPicture.length > 0, () => { void this.selectWallpaper(); });
      }.width('100%');
      Row() {
        Text('图案底纹').fontSize(16).fontColor(INK).layoutWeight(1);
        Toggle({ type: ToggleType.Switch, isOn: this.wallpaperDoodles }).attributeModifier(this.switchMaterial)
          .onChange((value: boolean) => {
          this.wallpaperDoodles = value;
          void this.saveAppearance();
        });
      }.width('100%');
      this.wallpaperPalette(LIGHT_WALLPAPERS, '浅色背景', false);
      this.wallpaperPalette(DARK_WALLPAPERS, '深色背景', true);
      if (this.feedback.length > 0) {
        Text(this.feedback).fontSize(14).fontColor(MUTED);
      }
    }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
  }

  @Builder
  private shellPanelActions() {
    Row({ space: 11 }) {
      this.iconButton($r('sys.symbol.chevron_left'), '返回', () => this.closePanel());
      Text(this.panelTitle()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK);
    }.width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 });
  }

  @Builder
  private shellPanel() {
    Column() {
      this.titleBar(() => { this.shellPanelActions(); }, 60);
      Scroll() {
        if (this.panel === 'lists') {
          this.listsPage();
        } else if (this.panel === 'community-new') {
          Column({ space: 14 }) {
            TextInput({ placeholder: '社群名称', text: this.communityName })
              .height(43).backgroundColor(PAPER).borderRadius(22).maxLength(100)
              .onChange((value: string) => { this.communityName = value; });
            Button(this.communityCreateState === 'loading' ? '正在创建' : '创建社群', { type: ButtonType.Capsule })
              .height(43).backgroundColor(INK).width('100%')
              .enabled(this.status === 'online' && this.communityName.trim().length > 0 &&
                this.communityCreateState !== 'loading')
              .onClick(() => this.createCommunity());
            if (this.communityCreateState === 'failed') {
              Text('尚未确认创建成功，请返回刷新社群列表。').fontSize(14).fontColor(MUTED);
            }
          }.width('100%').padding(17);
        } else if (this.panel === 'devices') {
          this.deviceSettings();
        } else if (this.panel === 'chat-menu') {
          Column() {
            this.menuRow($r('sys.symbol.archivebox'), '已归档会话', () => {
              this.panel = '';
              this.showArchived = true;
              this.resetChatSearch();
            });
            this.menuRow($r('sys.symbol.plus'), '管理分类', () => this.startLists());
            this.menuRow($r('sys.symbol.gearshape'), '聊天外观', () => this.tapAppearance());
          }.width('100%').padding(17);
        } else if (this.panel === 'calls-menu') {
          Column({ space: 12 }) {
            this.chip('同步通话记录', false, () => { this.loadActiveTab(true, 1); this.panel = ''; });
            Text('拨号、预约和实时通话暂未接通。').fontSize(14).fontColor(MUTED);
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
        } else if (this.panel === 'updates-menu') {
          this.menuRow($r('sys.symbol.clock'), '刷新关注的频道', () => { this.loadActiveTab(true, 0); this.panel = ''; });
        } else if (this.panel === 'settings-search') {
          Column({ space: 10 }) {
            TextInput({ placeholder: '搜索设置', text: this.settingsQuery }).height(43)
              .backgroundColor(PAPER).borderRadius(22).onChange((value: string) => { this.settingsQuery = value; });
            if ('分类列表'.includes(this.settingsQuery.trim())) {
              this.menuRow($r('sys.symbol.archivebox'), '分类列表', () => this.startLists());
            }
            if ('设备关联'.includes(this.settingsQuery.trim())) {
              this.menuRow($r('sys.symbol.link'), '设备关联', () => { this.panel = 'devices'; });
            }
            if ('账号'.includes(this.settingsQuery.trim())) {
              this.menuRow($r('sys.symbol.person'), '账号', () => { this.panel = 'account'; });
            }
          }.width('100%').padding(17);
        } else if (this.panel === 'contact-qr') {
          Column({ space: 15 }) {
            Text(this.accountName || 'WhatsApp 账号').fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK);
            QRCode('https://wa.me/' + this.accountPhone.split('@')[0]).width(210).height(210)
              .color(INK).backgroundColor(WHITE);
          }.width('100%').padding(22);
        } else if (this.panel === 'profile-edit') {
          Column({ space: 14 }) {
            TextInput({ placeholder: '显示姓名', text: this.profileName }).maxLength(25).height(43)
              .backgroundColor(PAPER).borderRadius(22).onChange((value: string) => { this.profileName = value; });
            Button(this.profileSaveState === 'loading' ? '正在保存' : '保存姓名', { type: ButtonType.Capsule })
              .height(43).width('100%').backgroundColor(INK)
              .enabled(this.status === 'online' && this.profileName.trim().length > 0 &&
                this.profileName.trim() !== this.accountName && this.profileSaveState !== 'loading')
              .onClick(() => {
                if (native.shellAction('profile-name', this.profileName.trim())) {
                  this.profileSaveState = 'loading';
                }
              });
            if (this.profileSaveState === 'failed' || this.profileSaveState === 'pending') {
              Text(this.profileSaveState === 'pending' ? '已保存，等待其他设备同步' : '未能保存，请重试')
                .fontSize(14).fontColor(MUTED);
            }
          }.width('100%').padding(17);
        } else if (this.panel === 'appearance') {
          this.appearancePage();
        } else if (this.panel === 'account') {
          Column({ space: 12 }) {
            this.avatar(this.accountName || 'WA', 76, this.accountPhone || this.accountLid);
            Text(this.accountName || 'WhatsApp 账号').fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
            if (this.accountPhone.length > 0) {
              Text('+' + this.accountPhone.split('@')[0]).fontSize(15).fontColor(MUTED);
            }
          }.width('100%').padding(24);
        } else if (this.panel === 'call' && this.selectedCall !== null) {
          Column({ space: 10 }) {
            this.avatar(this.callTitle(this.selectedCall.chat), 68, this.selectedCall.chat);
            Text(this.callTitle(this.selectedCall.chat)).fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
            Text(this.callKind(this.selectedCall)).fontSize(15).fontColor(MUTED);
            Text(messageDay(this.selectedCall.timestamp) + ' ' + messageClock(this.selectedCall.timestamp))
              .fontSize(15).fontColor(MUTED);
            if (this.selectedCall.duration > 0) {
              Text('时长 ' + this.selectedCall.duration.toString() + ' 秒').fontSize(15).fontColor(MUTED);
            }
          }.width('100%').padding(24);
        } else if (this.panel === 'status' && this.selectedStatus !== null) {
          Column({ space: 12 }) {
            Text(this.selectedStatus.sender || this.callTitle(this.selectedStatus.author))
              .fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK);
            ForEach(this.statuses.filter((status: StatusEntry): boolean => status.author === this.selectedStatus?.author),
              (status: StatusEntry) => {
                Column({ space: 6 }) {
                  Text(conversationTime(status.timestamp)).fontSize(12).fontColor(MUTED);
                  Text(status.text).fontSize(18).fontColor(INK);
                }.width('100%').alignItems(HorizontalAlign.Start).padding(18)
                  .backgroundColor(AVATAR_BG).borderRadius(17);
              }, (status: StatusEntry): string => status.id);
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
        } else {
          Text(this.cameraError).fontSize(15).fontColor(MUTED).padding(24);
        }
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  private openMessageAction(panel: string, message: ChatMessage): void {
    if (this.messageActionState === 'loading') {
      return;
    }
    this.dismissComposerTray();
    this.messageActionTarget = message;
    this.editDraft = panel === 'message-edit' ? message.text : '';
    this.messageActionState = 'idle';
    this.forwardingTo = null;
    this.forwardingSearch = '';
    this.panel = panel;
  }

  private requestMessageAction(kind: string, message: ChatMessage, value: string = ''): void {
    if (this.messageActionState === 'loading') {
      return;
    }
    const payload = JSON.stringify({ chat: message.chat, id: message.id, author: message.author,
      outgoing: message.outgoing, value: value });
    if (native.shellAction(kind, payload)) {
      this.messageActionState = 'loading';
      this.feedback = '';
    } else if (this.isMessageActionPanel()) {
      this.messageActionState = 'failed';
    } else {
      this.feedback = '消息操作需要 WhatsApp 连接。';
    }
  }

  private async copyMessage(message: ChatMessage): Promise<void> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, message.text));
      this.feedback = '已复制';
    } catch (_) {
      this.feedback = '无法复制消息';
    }
  }

  private canForward(message: ChatMessage): boolean {
    return !/^\[(图片|视频|语音|文件|贴纸|联系人|通话|位置|投票|活动)\]/.test(message.text);
  }

  private canEdit(message: ChatMessage): boolean {
    return message.outgoing && message.timestamp > 0 && Date.now() / 1000 - message.timestamp <= 15 * 60 &&
      this.canForward(message);
  }

  @Builder
  private reactionBar(message: ChatMessage) {
    Row({ space: 2 }) {
      ForEach(QUICK_REACTIONS, (emoji: string) => {
        Button(emoji).width(31).height(39).fontSize(21).padding(0).backgroundColor(Color.Transparent)
          .onClick(() => this.requestMessageAction('message-react', message, message.reaction === emoji ? '' : emoji));
      }, (emoji: string): string => emoji);
      Button('+', { type: ButtonType.Circle }).width(32).height(32).fontSize(20).padding(0)
        .backgroundColor(PAPER).fontColor(INK).accessibilityText('更多回应')
        .onClick(() => this.openMessageAction('reaction-picker', message));
    }.justifyContent(FlexAlign.Center).padding({ top: 4, bottom: 4 });
  }

  @Builder
  private bubbleMenu(message: ChatMessage) {
    Menu() {
      MenuItem(() => { this.reactionBar(message); });
      MenuItem({ content: '回复', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrowshape_turn_up_left')) })
        .onClick(() => this.startReply(message));
      if (this.canForward(message)) {
        MenuItem({ content: '转发', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrowshape_turn_up_right')) })
          .onClick(() => this.openMessageAction('message-forward', message));
      }
      MenuItem({ content: '拷贝', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.doc')) })
        .onClick(() => { void this.copyMessage(message); });
      if (this.canEdit(message)) {
        MenuItem({ content: '编辑', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.square_and_pencil')) })
          .onClick(() => this.openMessageAction('message-edit', message));
      }
      MenuItem({ content: '删除', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')) })
        .contentFontColor('#DF4B55').onClick(() => this.openMessageAction('message-delete', message));
      MenuItem({ content: '更多', symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.ellipsis_circle')) })
        .onClick(() => { this.receiptInfo = message; });
    }
  }

  @Builder
  private messageActionSheet() {
    Column({ space: 12 }) {
      if (this.messageActionTarget !== null) {
        Text(this.panel === 'message-forward' ? '转发消息' : this.panel === 'reaction-picker' ? '选择回应' : this.panel === 'message-edit' ? '编辑消息' : '删除消息')
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
        if (this.panel === 'message-forward') {
          TextInput({ placeholder: '搜索接收会话', text: this.forwardingSearch }).height(42).borderRadius(21)
            .backgroundColor(PAPER).onChange((value: string) => { this.forwardingSearch = value; });
          Scroll() {
            Column() {
              ForEach(this.chats.filter((chat: ChatRow): boolean =>
                chat.title.toLowerCase().includes(this.forwardingSearch.trim().toLowerCase())), (chat: ChatRow) => {
                this.recipient(chat.title, chat.id, () => { this.forwardingTo = chat; }, this.forwardingTo?.id === chat.id);
              }, (chat: ChatRow): string => chat.id);
            }.width('100%');
          }.width('100%').layoutWeight(1).scrollBar(BarState.Auto);
          Button(this.forwardingTo === null ? '选择接收会话' : '转发给 ' + this.forwardingTo.title, { type: ButtonType.Capsule })
            .height(42).backgroundColor(INK).fontColor(WHITE)
            .enabled(this.forwardingTo !== null && this.messageActionState !== 'loading' && this.status === 'online')
            .onClick(() => {
              if (this.messageActionTarget !== null && this.forwardingTo !== null) {
                this.requestMessageAction('message-forward', this.messageActionTarget, this.forwardingTo.id);
              }
            });
        } else if (this.panel === 'reaction-picker') {
          this.emojiPicker((emoji: string) => {
            if (this.messageActionTarget !== null) {
              this.requestMessageAction('message-react', this.messageActionTarget,
                this.messageActionTarget.reaction === emoji ? '' : emoji);
            }
          });
        } else if (this.panel === 'message-edit') {
          TextArea({ placeholder: '编辑消息', text: this.editDraft }).height(94).maxLength(4000)
            .backgroundColor(PAPER).borderRadius(16).onChange((value: string) => { this.editDraft = value; });
          Button('保存编辑', { type: ButtonType.Capsule }).height(42).fontColor(WHITE).backgroundColor(INK)
            .enabled(this.status === 'online' && this.messageActionState !== 'loading' &&
              this.editDraft.trim().length > 0 && this.editDraft !== this.messageActionTarget.text)
            .onClick(() => {
              if (this.messageActionTarget !== null) {
                this.requestMessageAction('message-edit', this.messageActionTarget, this.editDraft);
              }
            });
        } else {
          Text(this.messageActionTarget.text).fontSize(16).fontColor(MUTED).maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Button('为我删除').height(42).fontColor('#DF4B55').backgroundColor(PAPER)
            .enabled(this.messageActionState !== 'loading' && this.status === 'online')
            .onClick(() => {
              if (this.messageActionTarget !== null) {
                this.requestMessageAction('message-delete', this.messageActionTarget);
              }
            });
        }
        if (this.messageActionState === 'loading' || this.messageActionState === 'failed') {
          Text(this.messageActionState === 'loading' ? '正在处理' : '操作未确认，请稍后重试')
            .fontSize(14).fontColor(MUTED);
        }
        Button('取消', { type: ButtonType.Capsule }).height(38).fontColor(INK).backgroundColor(PAPER)
          .onClick(() => this.closePanel());
      }
    }.width('100%').height('100%').padding({ left: 20, right: 20, top: 8, bottom: 14 })
      .alignItems(HorizontalAlign.Start);
  }

  @Builder
  private appSheet() {
    if (this.panel === 'compose') {
      this.composeSheet();
    } else {
      this.messageActionSheet();
    }
  }

  @Builder
  private attachmentIcon(symbol: Resource, caption: string, accent: string, action: () => void) {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph(symbol).fontSize(23).fontColor([accent]);
      }.width(52).height(36).backgroundColor($r('app.color.zap_chat_panel')).borderRadius(18);
      Text(caption).fontSize(12).fontColor(BUBBLE_TEXT);
    }.layoutWeight(1).alignItems(HorizontalAlign.Center)
      .padding({ top: 6, bottom: 7 }).onClick(action);
  }

  @Builder
  private attachmentGrid() {
    Column({ space: 5 }) {
      Row() {
        this.attachmentIcon($r('sys.symbol.picture_on_square'), '照片', '#2786D4', () => {
          this.composerTray = ''; void this.choosePhoto();
        });
        this.attachmentIcon($r('sys.symbol.camera'), '相机', '#637986', () => {
          this.composerTray = ''; void this.takePhoto();
        });
        this.attachmentIcon($r('sys.symbol.mappin_and_rectangle'), '位置', '#00896F', () => this.openAttachment('location'));
        this.attachmentIcon($r('sys.symbol.person'), '联系人', '#687D87', () => this.openAttachment('contact'));
      }.width('100%');
      Row() {
        this.attachmentIcon($r('sys.symbol.doc'), '文档', '#008BB6', () => { void this.chooseDocument(); });
        this.attachmentIcon($r('sys.symbol.list_bullet'), '投票', '#A96B08', () => this.openAttachment('poll'));
        this.attachmentIcon($r('sys.symbol.calendar'), '活动', '#C34561', () => this.openAttachment('event'));
        Blank().layoutWeight(1);
      }.width('100%');
    }.width('100%').padding({ top: 8, bottom: 4 }).borderRadius(20)
      .backgroundColor($r('app.color.zap_composer'));
  }

  @Builder
  private attachmentEditor() {
    Column({ space: 9 }) {
      Row({ space: 8 }) {
        Text(this.composerTray === 'location' ? '发送位置' : this.composerTray === 'contact' ? '分享联系人' :
          this.composerTray === 'poll' ? '创建投票' : this.composerTray === 'event' ? '新建活动' : '发送文档')
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(BUBBLE_TEXT).layoutWeight(1);
        Button('关闭').fontSize(12).fontColor(BUBBLE_META).backgroundColor(Color.Transparent)
          .onClick(() => { this.composerTray = ''; });
      }.width('100%');
      if (this.composerTray === 'document') {
        Text(this.documentName || '尚未选择文档').fontColor(BUBBLE_TEXT).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Row({ space: 8 }) {
          this.chip('选择文件', false, () => { void this.chooseDocument(); });
          if (this.documentUri.length > 0) {
            this.chip('发送文档', true, () => { void this.sendDocument(); });
          }
        }.width('100%');
      } else if (this.composerTray === 'contact') {
        TextInput({ placeholder: '搜索联系人', text: this.attachmentText }).height(38)
          .onChange((value: string) => { this.attachmentText = value; });
        Scroll() {
          Column() {
            ForEach(this.contacts.filter((item: DirectoryEntry): boolean =>
              item.title.toLowerCase().includes(this.attachmentText.toLowerCase())), (item: DirectoryEntry) => {
              this.chip(item.title, this.contactToShare?.id === item.id, () => { this.contactToShare = item; });
            }, (item: DirectoryEntry): string => item.id);
          }.width('100%').alignItems(HorizontalAlign.Start);
        }.height(105).width('100%').scrollBar(BarState.Off);
        if (this.contactToShare !== null) {
          this.chip('发送所选联系人', true, () => this.sendStructuredAttachment());
        }
      } else {
        TextInput({
          placeholder: this.composerTray === 'location' ? '纬度' : this.composerTray === 'event' ? '活动名称' : '投票问题',
          text: this.attachmentText
        }).height(39).maxLength(120).onChange((value: string) => { this.attachmentText = value; });
        if (this.composerTray === 'poll') {
          TextArea({ placeholder: '每行填写一个投票选项', text: this.attachmentDetail }).height(84).maxLength(2048)
            .onChange((value: string) => { this.attachmentDetail = value; });
          Row() {
            Text('允许多选').fontSize(13).fontColor(BUBBLE_TEXT).layoutWeight(1);
            Toggle({ type: ToggleType.Switch, isOn: this.pollMultiple }).attributeModifier(this.switchMaterial)
              .onChange((value: boolean) => { this.pollMultiple = value; });
          }.width('100%');
        } else {
          TextInput({ placeholder: this.composerTray === 'location' ? '经度' : 'YYYY-MM-DD HH:mm',
            text: this.attachmentDetail }).height(39).maxLength(32)
            .onChange((value: string) => { this.attachmentDetail = value; });
        }
        Button(this.sending ? '发送中' : '发送', { type: ButtonType.Capsule }).height(38)
          .backgroundColor('#008069').fontColor('#FFFFFF').enabled(this.status === 'online' && !this.sending)
          .onClick(() => this.sendStructuredAttachment());
      }
    }.width('100%').padding(12).backgroundColor($r('app.color.zap_composer')).borderRadius(18)
      .alignItems(HorizontalAlign.Start);
  }

  private composerHeight(): number {
    if (this.draft.length === 0) {
      return 44;
    }
    const context = this.getUIContext();
    const available = Math.max(95, this.conversationWidth - 172);
    const lines = this.draft.split('\n').reduce((count: number, line: string): number => count +
      Math.max(1, Math.ceil(context.px2vp(context.getMeasureUtils().measureText({
        textContent: line, fontSize: 16
      })) / available)), 0);
    return 44 + 19 * (Math.min(5, lines) - 1);
  }

  private toggleTray(tray: string): void {
    this.getUIContext().getFocusController().clearFocus();
    this.composerTray = this.composerTray === tray ? '' : tray;
  }

  @Builder
  private composerInput() {
    Row({ space: 6 }) {
      this.iconButton($r('sys.symbol.plus'), '附件', () => this.toggleTray('attachment'));
      this.iconButton($r('sys.symbol.face_smiling'), '表情', () => this.toggleTray('emoji'));
      TextArea({ placeholder: '输入消息', text: this.draft })
        .layoutWeight(1).height('100%').padding({ left: 12, right: 12, top: 9, bottom: 8 })
        .maxLength(4000).fontSize(16).fontColor(BUBBLE_TEXT).placeholderColor(BUBBLE_META)
        .backgroundColor(Color.Transparent)
        .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN).borderRadius(22).clip(true)
        .onFocus(() => { this.composerTray = ''; })
        .onChange((value: string) => { this.draft = value; });
      if (this.draft.trim().length === 0 && !(this.photoPath.length > 0 && this.photoChat === this.selected)) {
        this.iconButton($r('sys.symbol.camera'), '拍照', () => {
          this.composerTray = '';
          void this.takePhoto();
        });
      } else {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.paperplane')).fontSize(20).fontColor([$r('sys.color.brand')]);
        }.width(40).height(40).borderRadius(20).clip(true)
          .attributeModifier(this.headerMaterial)
          .accessibilityText(this.sending ? '发送中' : '发送')
          .enabled(this.status === 'online' && !this.sending && !this.preparingPhoto)
          .onClick(() => { void this.send(); });
      }
    }.width('100%').height('100%').alignItems(VerticalAlign.Bottom);
  }

  @Builder
  private emojiPicker(onChoose: (emoji: string) => void) {
    Grid() {
      ForEach(EMOJI_CHOICES, (emoji: string) => {
        GridItem() {
          Button(emoji).width('100%').height(39).fontSize(24).backgroundColor(Color.Transparent)
            .onClick(() => onChoose(emoji));
        }
      }, (emoji: string): string => emoji);
    }.width('100%').height(169).columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
      .rowsGap(2).padding({ left: 6, right: 6, top: 6, bottom: 6 }).borderRadius(19)
      .backgroundColor($r('app.color.zap_composer')).scrollBar(BarState.Auto);
  }

  @Builder
  private messageComposer() {
    Column({ space: 6 }) {
      if (this.replyTo !== null) {
        Row({ space: 9 }) {
          Column({ space: 3 }) {
            Text(this.replyTo.outgoing ? '你' : this.replyTo.sender || this.title)
              .fontSize(12).fontWeight(FontWeight.Bold).fontColor($r('app.color.zap_quote_accent'));
            Text(this.replyTo.text).fontSize(13).fontColor(BUBBLE_META).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          Button('取消').fontSize(12).fontColor(BUBBLE_META).backgroundColor(Color.Transparent)
            .onClick(() => this.cancelReply());
        }.width('100%').padding({ left: 11, right: 5, top: 5, bottom: 5 })
          .borderRadius(9).borderWidth({ left: 3 }).borderColor($r('app.color.zap_quote_accent'))
          .backgroundColor($r('app.color.zap_quote'));
      }
      if (this.photoPath.length > 0 && this.photoChat === this.selected) {
        Row({ space: 12 }) {
          Image(fileUri.getUriFromPath(this.photoPath)).width(54).height(54)
            .objectFit(ImageFit.Cover).borderRadius(8).accessibilityText('待发送照片');
          Text('待发送照片').fontSize(14).fontColor(BUBBLE_TEXT).layoutWeight(1);
          Button('移除').enabled(!this.sending && !this.preparingPhoto).onClick(() => this.clearPhoto());
        }.width('100%').padding(6);
      }
      this.titleBar(() => { this.composerInput(); }, this.composerHeight());
      if (this.composerTray === 'attachment') {
        this.attachmentGrid();
      } else if (this.composerTray === 'emoji') {
        this.emojiPicker((emoji: string) => {
          if (this.draft.length + emoji.length <= 4000) {
            this.draft += emoji;
          }
        });
      }
      if (['location', 'contact', 'document', 'poll', 'event'].includes(this.composerTray)) {
        this.attachmentEditor();
      }
    }.width('100%').padding({ left: 9, right: 9, top: 5, bottom: 7 });
  }

  @Builder
  private chatMessages() {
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
                    .fontSize(12).fontWeight(FontWeight.Medium).fontColor(BUBBLE_META)
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .backgroundColor($r('app.color.zap_composer')).borderRadius(7).margin({ top: 9, bottom: 3 });
                }
                Row({ space: 7 }) {
                  if (!row.message.outgoing && row.message.chat.endsWith('@g.us')) {
                    if (row.tailed) {
                      this.avatar(this.groupSender(row.message), 28, row.message.author);
                    } else {
                      Blank().width(28);
                    }
                  }
                  Column({ space: 4 }) {
                    if (row.tailed && !row.message.outgoing && row.message.chat.endsWith('@g.us')) {
                      Text(this.groupSender(row.message)).fontSize(13).fontWeight(FontWeight.Bold).fontColor(INK)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }
                    if (row.message.quote.length > 0) {
                      Column({ space: 4 }) {
                        Text('引用消息').fontSize(11).fontWeight(FontWeight.Bold).fontColor($r('app.color.zap_quote_accent'));
                        Text(row.message.quote).fontSize(13).fontColor(BUBBLE_META).maxLines(2)
                          .textOverflow({ overflow: TextOverflow.Ellipsis });
                      }.alignItems(HorizontalAlign.Start).padding({ left: 9, right: 9, top: 6, bottom: 6 })
                        .backgroundColor($r('app.color.zap_quote')).borderRadius(6)
                        .borderWidth({ left: 3 }).borderColor($r('app.color.zap_quote_accent'));
                    }
                    if (this.compactMessage(row.message)) {
                      Row({ space: 7 }) {
                        this.bubbleText(row.message);
                        this.bubbleMetadata(row.message);
                      }.alignItems(VerticalAlign.Bottom);
                    } else {
                      this.bubbleText(row.message);
                      Row() { this.bubbleMetadata(row.message); }.alignSelf(ItemAlign.End);
                    }
                    if (row.message.reaction.length > 0) {
                      Text(row.message.reaction).fontSize(16).padding({ left: 6, right: 6, top: 1, bottom: 1 })
                        .backgroundColor($r('app.color.zap_quote')).borderRadius(10);
                    }
                  }.alignItems(HorizontalAlign.Start).constraintSize({
                    maxWidth: !row.message.outgoing && row.message.chat.endsWith('@g.us') ? '76%' : '83%'
                  })
                    .padding({ top: 6, left: 10, right: 10, bottom: 5 })
                    .backgroundColor(this.bubbleFill(row.message.outgoing))
                    .borderRadius({
                      topLeft: row.tailed && !row.message.outgoing ? 2 : BUBBLE_RADIUS,
                      topRight: row.tailed && row.message.outgoing ? 2 : BUBBLE_RADIUS,
                      bottomLeft: BUBBLE_RADIUS,
                      bottomRight: BUBBLE_RADIUS
                    })
                    .bindContextMenu(this.bubbleMenu(row.message), ResponseType.LongPress, {
                      systemMaterial: this.menuMaterial, preview: MenuPreviewMode.IMAGE
                    });
                }.width('100%').alignItems(VerticalAlign.Bottom)
                  .justifyContent(row.message.outgoing ? FlexAlign.End : FlexAlign.Start);
              }.width('100%');
            }
          }, (row: MessageRow): string =>
            JSON.stringify([row.message.id, row.message.outgoing, row.message.author, row.day,
              row.tailed, row.message.delivery, row.message.sender, row.message.groupDelivered, row.message.groupRead, row.message.reaction, row.message.editedAt]));
        }.width('100%').height('100%').padding({ left: 13, right: 13 })
          .contentStartOffset(66 + this.topInset()).contentEndOffset(this.chatInputInset + this.bottomInset() + 10)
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
          .margin({ right: 15, bottom: this.chatInputInset + this.bottomInset() + 12 }).accessibilityText('回到最新消息')
          .onClick(() => this.scrollToLatest());
      }
    }.width('100%').height('100%')
      .onClick(() => this.dismissComposerTray())
      .onAreaChange((_previous: Area, current: Area) => {
        this.conversationWidth = Number(current.width);
      });
  }

  @Builder
  private chat() {
    Stack() {
      this.chatMessages();
      Column() {
        this.header();
        Blank().layoutWeight(1).hitTestBehavior(HitTestMode.Transparent);
        Column() {
          if (this.feedback.length > 0) {
            Text(this.feedback).fontSize(13).fontColor('#855324').padding(6);
          }
          this.messageComposer();
        }.width('100%').hitTestBehavior(HitTestMode.Transparent)
          .onAreaChange((_previous: Area, current: Area) => {
            const height = Number(current.height);
            if (height > 0 && Math.abs(height - this.chatInputInset) > 1) {
              this.chatInputInset = height;
              if (this.chatListMounted && !this.showLatest) {
                this.scrollToLatest();
              }
            }
          });
      }.width('100%').height('100%')
        .padding({ top: this.topInset(), bottom: this.bottomInset() }).hitTestBehavior(HitTestMode.Transparent);
    }.width('100%').layoutWeight(1);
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
        Text(message.delivery >= 3 ? '已读' : message.delivery === 2 ? '已送达' :
          message.delivery === 1 ? '已发送' : '送达回执未同步')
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
      if (this.rootVisible() || this.selected.length > 0) {
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.rootVisible()) {
            // Keep the list mounted so its scroll position survives opening a chat.
            Column() {
              this.homeTabs();
            }.width('100%').height('100%')
              .visibility(this.selected.length === 0 && (this.panel.length === 0 || this.isSheetPanel()) ? Visibility.Visible : Visibility.Hidden);
          }
          if (this.panel.length > 0 && !this.isSheetPanel()) {
            Column() { this.shellPanel(); }.width('100%').height('100%')
              .padding({ top: this.topInset(), bottom: this.bottomInset() }).backgroundColor(WHITE);
          } else if (this.selected.length > 0) {
            Column() {
              if (this.receiptInfo !== null) {
                this.header();
                this.messageInfo(this.receiptInfo);
              } else if (this.showingInfo) {
                this.header();
                this.chatInfo();
              } else {
                this.chat();
              }
            }.width('100%').height('100%')
              .padding({ top: this.showingInfo || this.receiptInfo !== null ? this.topInset() : 0,
                bottom: this.showingInfo || this.receiptInfo !== null ? this.bottomInset() : 0 })
              .backgroundColor(this.showingInfo || this.receiptInfo !== null ? WHITE : this.chatBackdrop())
              .backgroundImage(this.showingInfo || this.receiptInfo !== null ? '' :
                this.wallpaperPicture || (this.wallpaperDoodles ? $r('app.media.zapfast_wallpaper') : ''),
                this.wallpaperPicture ? ImageRepeat.NoRepeat : ImageRepeat.XY)
              .backgroundImageSize(this.wallpaperPicture ? ImageSize.Cover : { width: 374, height: 666 })
              .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
          }
        }.layoutWeight(1).width('100%');
      } else if (this.openingLocal) {
        Column({ space: 12 }) {
          LoadingProgress().width(28).height(28).color(INK);
          Text('正在打开本地会话').fontSize(15).fontColor(MUTED);
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        Column() {
          this.header();
          this.pairing();
        }.width('100%').layoutWeight(1).padding({ top: this.topInset(), bottom: this.bottomInset() });
      }
    }.width('100%').height('100%')
      .backgroundColor(this.selected.length > 0 && this.panel.length === 0
        ? this.chatBackdrop() : this.tab === 4 && this.panel.length === 0 ? PAPER : WHITE)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet(this.isSheetPanel(), this.appSheet(), {
        height: this.panel === 'compose' ? '92%' : this.panel === 'message-forward' ? '72%' : 340,
        dragBar: true,
        showClose: false,
        preferType: SheetType.BOTTOM,
        systemMaterial: this.menuMaterial,
        onDisappear: () => { if (this.isSheetPanel()) this.closePanel(); }
      });
  }
}
