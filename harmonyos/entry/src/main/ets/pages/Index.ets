import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import native from 'libwhatsaqq.so';
import { DARK_WALLPAPERS, LIGHT_WALLPAPERS } from '../service/Appearance';
import { loadSessionKey } from '../service/SessionKey';
import { conversationTime, messageClock, messageDay } from '../service/MessageTime';

const PAPER = $r('app.color.app_paper');
const FLOATING_TABS_API = 26;
const HISTORY_LOOKAHEAD = 12;
const CHAT_SEARCH_DRAG = 14;
const HOME_INSET = 17;
const HOME_TOP = 10;
const WHITE = $r('app.color.app_surface');
const INK = $r('app.color.app_ink');
const MUTED = $r('app.color.app_muted');
const MINT = $r('app.color.app_selected');
const LINE = $r('app.color.app_line');
const AVATAR_BG = $r('app.color.app_avatar');
// ZapFast's light conversation palette (src/theme.rs).
const CHAT_CANVAS = $r('app.color.zap_chat_canvas');
const BUBBLE_IN = $r('app.color.zap_bubble_in');
const BUBBLE_OUT = $r('app.color.zap_bubble_out');
const BUBBLE_TEXT = $r('app.color.zap_bubble_text');
const BUBBLE_META = $r('app.color.zap_bubble_meta');
const READ_TICK = $r('app.color.zap_read');
const BUBBLE_RADIUS = 10;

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
  @State private wallpaperColor: string = '';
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
  @State private selectedCall: CallEntry | null = null;
  @State private selectedStatus: StatusEntry | null = null;
  @State private listName: string = '';
  @State private listMembers: string[] = [];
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
  private askedForFavorites: boolean = false;
  private askedForCalls: boolean = false;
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
  private lastSentPhoto: string = '';
  private lastSentReply: string = '';
  private sendingAttachment: boolean = false;
  private readonly drafts: Map<string, string> = new Map();
  private readonly replyDrafts: Map<string, ChatMessage> = new Map();
  private readonly scroller: Scroller = new Scroller();
  private readonly conversationScroller: Scroller = new Scroller();
  private chatSearchHandled: boolean = false;
  private appearanceLoaded: boolean = false;
  private readonly messageSource: ChatMessages = new ChatMessages();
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
      this.composerTray = '';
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
      this.tab = 3;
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
        : chat.title || this.chatTitle(chat.id),
      preview: chat.preview,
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

  private closePanel(): void {
    if (this.panel === 'compose' && this.photoChat.length === 0) {
      this.clearPhoto();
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
    this.composeSearch = '';
    this.composeState = 'idle';
    this.panel = 'compose';
    native.shellAction('contacts', '');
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
      this.tab = 3;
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
      const color = await store.get('wallpaperColor', '');
      const doodles = await store.get('wallpaperDoodles', true);
      const picture = await store.get('wallpaperPicture', false);
      this.appearanceTheme = typeof theme === 'string' ? theme : 'system';
      this.wallpaperColor = typeof color === 'string' ? color : '';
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
      await store.put('wallpaperColor', this.wallpaperColor);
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
    return this.wallpaperColor || (this.appearanceTheme === 'messages' ? $r('app.color.zap_messages_canvas') : CHAT_CANVAS);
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
    Image(message.delivery >= 3 ? $r('app.media.delivery_ticks_read')
      : message.delivery === 2 ? $r('app.media.delivery_ticks') : $r('app.media.delivery_tick'))
      .width(message.delivery >= 2 ? 16 : 13).height(13).objectFit(ImageFit.Contain)
      .accessibilityText(message.delivery >= 3 ? '已读，消息信息' :
        message.delivery === 2 ? '已送达，消息信息' : '已发送，消息信息')
      .onClick(() => { this.receiptInfo = message; });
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
    return textWidth + (message.outgoing && message.delivery > 0 ? 80 : 58) <
      (this.conversationWidth - (group ? 66 : 30)) * (group ? 0.76 : 0.83);
  }

  @Builder
  private bubbleMetadata(message: ChatMessage) {
    Row({ space: 3 }) {
      if (message.timestamp > 0) {
        Text(messageClock(message.timestamp)).fontSize(11).fontColor(BUBBLE_META).maxLines(1);
      }
      if (message.outgoing && message.delivery > 0) {
        this.delivery(message);
      }
    }.alignItems(VerticalAlign.Center);
  }

  @Builder
  private bubbleText(message: ChatMessage) {
    Text(message.text).fontSize(16).fontColor(this.appearanceTheme === 'messages'
      ? message.outgoing ? $r('app.color.zap_messages_ink') : $r('app.color.zap_messages_text')
      : BUBBLE_TEXT).copyOption(CopyOptions.LocalDevice);
  }

  @Builder
  private header() {
    Row({ space: 11 }) {
      if (this.selected.length > 0) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(19).fontColor([BUBBLE_TEXT]);
        }.width(40).height(40).backgroundColor($r('app.color.zap_composer'))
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
            Text(this.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(BUBBLE_TEXT)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.status !== 'online' || this.selected.endsWith('@g.us')) {
              Text(this.status === 'online' ? '群聊' : this.connectionLabel()).fontSize(12).fontColor(BUBBLE_META);
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        }.layoutWeight(1).onClick(() => this.openChatInfo())
          .accessibilityText(this.title + '，会话信息');
      } else {
        Text('WhatsAqq').fontSize(23).fontWeight(FontWeight.Bold).fontColor(INK);
      }
    }.width('100%').padding({ left: 14, right: 16, top: 9, bottom: 9 })
      .backgroundColor(this.selected.length > 0 ? $r('app.color.zap_chat_panel') : WHITE)
      .borderWidth({ bottom: 1 }).borderColor($r('app.color.zap_bubble_body_border'));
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
  private iconButton(icon: Resource, label: string, action: () => void, primary: boolean = false) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(21).fontColor([primary ? WHITE : INK]);
    }.width(40).height(40).backgroundColor(primary ? INK : PAPER)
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
  private conversationList() {
    Column() {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          if (this.showArchived) {
            this.iconButton($r('sys.symbol.chevron_left'), '返回全部会话', () => {
              this.showArchived = false;
              this.resetChatSearch();
            });
          } else {
            this.iconButton($r('sys.symbol.ellipsis_circle'), '会话菜单', () => { this.panel = 'chat-menu'; });
            Blank();
            this.iconButton($r('sys.symbol.camera'), '相机', () => { void this.takePhoto(); });
            this.iconButton($r('sys.symbol.plus'), '新对话', () => this.beginCompose(), true);
          }
        }.width('100%');
        this.pageHeading(this.showArchived ? '已归档' : '会话',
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
        .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP, bottom: 8 });

      List({ scroller: this.conversationScroller }) {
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
                  Text(conversationTime(chat.timestamp)).fontSize(12).fontColor(MUTED);
                }.width('100%');
                Row({ space: 8 }) {
                  Text(chat.preview).fontSize(14).fontColor(MUTED).layoutWeight(1).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (chat.unread > 0) {
                    Text(chat.unread.toString()).fontSize(11).fontColor(WHITE).fontWeight(FontWeight.Bold)
                      .height(20).constraintSize({ minWidth: 20 }).padding({ left: 5, right: 5 })
                      .textAlign(TextAlign.Center).backgroundColor(INK).borderRadius(10);
                  }
                }.width('100%');
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            }.width('100%').constraintSize({ minHeight: 68 })
              .padding({ top: 10, bottom: 10, left: 10, right: 10 })
              .backgroundColor(WHITE).onClick(() => this.openChat(chat));
          }
        }, (chat: ChatRow): string => JSON.stringify([chat.id, chat.title, chat.timestamp, chat.preview, chat.unread]));
        if (this.matchingChats().length === 0) {
          ListItem() {
            Text(this.search.trim().length > 0 ? '没有匹配的会话' :
              this.category === 1 ? '没有未读会话' : this.category === 2 ? '没有收藏会话' : '暂无会话')
              .width('100%').textAlign(TextAlign.Center).fontSize(15).fontColor(MUTED).padding(26);
          }
        }
      }.layoutWeight(1).width('100%').padding({ left: 8, right: 8 })
        .contentEndOffset(deviceInfo.sdkApiVersion >= FLOATING_TABS_API ? 80 : 0)
        .divider({ strokeWidth: 1, color: LINE, startMargin: 66, endMargin: 12 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: CHAT_SEARCH_DRAG })
          .onActionStart((event: GestureEvent) => {
            this.chatSearchHandled = false;
            this.trackChatSearch(event.offsetY);
          })
          .onActionUpdate((event: GestureEvent) => this.trackChatSearch(event.offsetY)));
    }.width('100%').height('100%').backgroundColor(WHITE);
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
  private updatesPage() {
    Scroll() {
      Column({ space: 13 }) {
        Row() {
          this.iconButton($r('sys.symbol.ellipsis_circle'), '动态菜单', () => { this.panel = 'updates-menu'; });
          Blank();
        }.width('100%');
        this.pageHeading('动态');
        this.sectionTitle('状态');
        Row({ space: 12 }) {
          this.avatar(this.accountName || 'WA', 48, this.accountPhone || this.accountLid);
          Column({ space: 4 }) {
            Text('我的状态').fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK);
            Text('状态发布暂未接通').fontSize(13).fontColor(MUTED);
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        }.width('100%').padding(12).backgroundColor(PAPER).borderRadius(17);
        ForEach(this.statuses, (status: StatusEntry) => {
          Row({ space: 12 }) {
            this.avatar(status.sender || this.callTitle(status.author), 42, status.author);
            Column({ space: 5 }) {
              Text(status.sender || this.callTitle(status.author)).fontSize(16).fontColor(INK);
              Text(conversationTime(status.timestamp)).fontSize(13).fontColor(MUTED);
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          }.width('100%').padding(8).onClick(() => {
            this.selectedStatus = status;
            this.panel = 'status';
          });
        }, (status: StatusEntry): string => status.author + status.id);
        this.sectionTitle('频道');
        if (this.channels.length === 0) {
          this.directoryState(this.channelsState, '尚未关注频道', () => this.loadActiveTab(true, 0));
        }
        ForEach(this.channels, (channel: DirectoryEntry) => {
          Column({ space: 5 }) {
            Text(channel.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK);
            if (channel.subtitle.length > 0) {
              Text(channel.subtitle).fontSize(13).fontColor(MUTED).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }.alignItems(HorizontalAlign.Start).width('100%').padding(12).backgroundColor(PAPER).borderRadius(16);
        }, (channel: DirectoryEntry): string => channel.id);
      }.alignItems(HorizontalAlign.Start).width('100%')
        .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP, bottom: 95 });
    }.width('100%').height('100%').scrollBar(BarState.Off).backgroundColor(WHITE);
  }

  @Builder
  private callsPage() {
    Column({ space: 12 }) {
      Column({ space: 12 }) {
        Row() {
          this.iconButton($r('sys.symbol.ellipsis_circle'), '通话菜单', () => { this.panel = 'calls-menu'; });
          Blank();
        }.width('100%');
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
      }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP });
      List() {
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
      }.layoutWeight(1).width('100%').padding({ left: 8, right: 8 })
        .contentEndOffset(deviceInfo.sdkApiVersion >= FLOATING_TABS_API ? 80 : 0)
        .divider({ strokeWidth: 1, color: LINE, startMargin: 62, endMargin: 12 }).scrollBar(BarState.Off);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private communitiesPage() {
    Scroll() {
      Column({ space: 16 }) {
        Row() {
          Blank();
          this.iconButton($r('sys.symbol.plus'), '新建社群', () => this.startCommunity(), true);
        }.width('100%');
        this.pageHeading('社群');
        if (this.communities.length === 0) {
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.person_2')).fontSize(42).fontColor([INK])
              .width(90).height(76).backgroundColor(AVATAR_BG).borderRadius(28);
            this.directoryState(this.communitiesState, '你加入的社群会显示在这里', () => this.loadActiveTab(true, 2));
          }.width('100%').alignItems(HorizontalAlign.Start).padding(20).backgroundColor(PAPER).borderRadius(22);
        }
        ForEach(this.communities, (community: DirectoryEntry) => {
          Row({ space: 12 }) {
            this.avatar(community.title, 48, community.id);
            Column({ space: 5 }) {
              Text(community.title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(INK);
              if (community.subtitle.length > 0) {
                Text(community.subtitle).fontSize(13).fontColor(MUTED);
              }
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          }.width('100%').padding(12).backgroundColor(PAPER).borderRadius(18);
        }, (community: DirectoryEntry): string => community.id);
        if (this.communitiesState === 'ready' && this.communities.length === 0) {
          Button('新建社群', { type: ButtonType.Capsule }).height(43).width('100%').backgroundColor(INK)
            .onClick(() => this.startCommunity());
        } else {
          this.chip('刷新社群', false, () => this.loadActiveTab(true, 2));
        }
      }.alignItems(HorizontalAlign.Start).width('100%')
        .padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP, bottom: 95 });
    }.width('100%').height('100%').scrollBar(BarState.Off).backgroundColor(WHITE);
  }

  @Builder
  private profile() {
    Scroll() {
      Column({ space: 18 }) {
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
            this.tab = 3;
          });
        }.width('100%').backgroundColor(WHITE).borderRadius(18);
        Column() {
          this.menuRow($r('sys.symbol.person'), '账号', () => { this.panel = 'account'; });
          Divider().color(LINE).margin({ left: 47 });
          this.menuRow($r('sys.symbol.link'), '设备关联', () => { this.panel = 'devices'; });
          Divider().color(LINE).margin({ left: 47 });
          this.menuRow($r('sys.symbol.gearshape'), '聊天外观', () => this.tapAppearance());
        }.width('100%').backgroundColor(WHITE).borderRadius(18);
      }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_TOP, bottom: 95 });
    }.width('100%').height('100%').scrollBar(BarState.Off).backgroundColor(PAPER);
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
      if (index === 4 && (this.avatars.get(this.accountPhone || this.accountLid) ?? '').length > 0) {
        this.avatar(this.accountName || 'WA', 21, this.accountPhone || this.accountLid);
      } else {
        SymbolGlyph(icon).fontSize(21).fontColor([this.tab === index ? INK : MUTED]);
      }
      Text(label).fontSize(11).fontWeight(this.tab === index ? FontWeight.Bold : FontWeight.Regular)
        .fontColor(this.tab === index ? INK : MUTED);
    }.width('100%').height('100%').justifyContent(FlexAlign.Center);
  }

  @Builder
  private homeTabs() {
    Tabs({ barPosition: BarPosition.End, index: this.tab }) {
      TabContent() { this.updatesPage(); }
        .tabBar(this.tabLabel('动态', $r('sys.symbol.clock'), 0))
        .onWillShow(() => this.loadActiveTab(false, 0));
      TabContent() { this.callsPage(); }
        .tabBar(this.tabLabel('通话', $r('sys.symbol.phone'), 1))
        .onWillShow(() => this.loadActiveTab(false, 1));
      TabContent() { this.communitiesPage(); }
        .tabBar(this.tabLabel('社群', $r('sys.symbol.person_2'), 2))
        .onWillShow(() => this.loadActiveTab(false, 2));
      TabContent() { this.conversationList(); }.tabBar(this.tabLabel('会话', $r('sys.symbol.message'), 3));
      TabContent() { this.profile(); }.tabBar(this.tabLabel('我的', $r('sys.symbol.person'), 4));
    }.layoutWeight(1).width('100%').vertical(false).barHeight(59).attributeModifier(this.tabsMaterial)
      .onChange((index: number) => {
        this.tab = index;
        this.loadActiveTab(false, index);
      });
  }

  @Builder
  private composePage() {
    Column({ space: 13 }) {
      if (this.photoPath.length > 0 && this.photoChat.length === 0) {
        Image(fileUri.getUriFromPath(this.photoPath)).width('100%').height(160).objectFit(ImageFit.Contain)
          .accessibilityText('待发送照片');
        Text('选择照片接收人').fontSize(14).fontColor(MUTED);
      }
      Row({ space: 8 }) {
        TextInput({ placeholder: '手机号（含国际区号）', text: this.composeNumber }).type(InputType.PhoneNumber)
          .onChange((value: string) => { this.composeNumber = value; }).layoutWeight(1)
          .height(43).backgroundColor(PAPER).borderRadius(22);
        Button('查找', { type: ButtonType.Capsule }).height(40).backgroundColor(INK)
          .enabled(this.status === 'online' && this.composeState !== 'loading' && this.composeNumber.trim().length > 0)
          .onClick(() => this.findContact(this.composeNumber));
      }.width('100%');
      if (this.composeState !== 'idle' && this.composeState !== 'ready') {
        Text(this.composeState === 'loading' ? '正在查找' : this.composeState === 'invalid' ? '请输入含国际区号的手机号'
          : this.composeState === 'not_found' ? '这个号码未注册 WhatsApp' : '查找未完成，请检查连接后重试')
          .fontSize(14).fontColor(MUTED);
      }
      TextInput({ placeholder: '搜索联系人和会话', text: this.composeSearch })
        .onChange((value: string) => { this.composeSearch = value; })
        .height(43).backgroundColor(PAPER).borderRadius(22);
      if (this.accountPhone.length > 0 && this.composeSearch.length === 0) {
        this.menuRow($r('sys.symbol.person'), '给自己发消息',
          () => this.findContact(this.accountPhone.split('@')[0]));
      }
      ForEach(this.chats.filter((chat: ChatRow): boolean => chat.title.toLowerCase().includes(this.composeSearch.toLowerCase())),
        (chat: ChatRow) => {
          this.menuRow($r('sys.symbol.message'), chat.title, () => {
            this.panel = '';
            this.openChat(chat);
          });
        }, (chat: ChatRow): string => chat.id);
      ForEach(this.contacts.filter((contact: DirectoryEntry): boolean =>
        contact.title.toLowerCase().includes(this.composeSearch.toLowerCase()) &&
        !this.chats.some((chat: ChatRow): boolean => chat.id === contact.id)),
        (contact: DirectoryEntry) => {
          this.menuRow($r('sys.symbol.person'), contact.title, () => this.findContact(contact.id.split('@')[0]));
        }, (contact: DirectoryEntry): string => contact.id);
    }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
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
  private wallpaperPalette(colors: string[], title: string) {
    this.sectionTitle(title);
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
      ForEach(colors, (color: string) => {
        Button({ type: ButtonType.Circle }) {
          if (this.wallpaperColor === color && this.wallpaperPicture.length === 0) {
            Text('✓').fontSize(18).fontColor('#FFFFFF').textShadow({ radius: 4, color: '#242424' });
          }
        }.width(38).height(38).margin({ right: 8, bottom: 8 }).backgroundColor(color)
          .border({ width: 1, color: LINE }).accessibilityText('背景颜色 ' + color)
          .onClick(() => {
            this.wallpaperPicture = '';
            this.wallpaperColor = color;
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
        this.chip('主题默认', this.wallpaperColor.length === 0 && this.wallpaperPicture.length === 0, () => {
          this.wallpaperColor = '';
          this.wallpaperPicture = '';
          void this.saveAppearance();
        });
        this.chip('选照片', this.wallpaperPicture.length > 0, () => { void this.selectWallpaper(); });
      }.width('100%');
      Row() {
        Text('图案底纹').fontSize(16).fontColor(INK).layoutWeight(1);
        Toggle({ type: ToggleType.Switch, isOn: this.wallpaperDoodles }).onChange((value: boolean) => {
          this.wallpaperDoodles = value;
          void this.saveAppearance();
        });
      }.width('100%');
      this.wallpaperPalette(LIGHT_WALLPAPERS, '浅色背景');
      this.wallpaperPalette(DARK_WALLPAPERS, '深色背景');
      if (this.feedback.length > 0) {
        Text(this.feedback).fontSize(14).fontColor(MUTED);
      }
    }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
  }

  @Builder
  private shellPanel() {
    Column() {
      Row({ space: 11 }) {
        this.iconButton($r('sys.symbol.chevron_left'), '返回', () => this.closePanel());
        Text(this.panelTitle()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK);
      }.width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 });
      Scroll() {
        if (this.panel === 'compose') {
          this.composePage();
        } else if (this.panel === 'lists') {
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
            Text(this.selectedStatus.text).fontSize(18).fontColor(INK).padding(18)
              .width('100%').backgroundColor(AVATAR_BG).borderRadius(17);
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
        } else {
          Text(this.cameraError).fontSize(15).fontColor(MUTED).padding(24);
        }
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private bubbleMenu(message: ChatMessage) {
    Menu() {
      MenuItem({ content: '回复' }).onClick(() => this.startReply(message));
      if (message.outgoing && message.delivery > 0) {
        MenuItem({ content: '消息信息' }).onClick(() => { this.receiptInfo = message; });
      }
    }
  }

  @Builder
  private composerButton(icon: Resource, label: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(22).fontColor([BUBBLE_META]);
    }.width(39).height(39).backgroundColor(Color.Transparent)
      .accessibilityText(label).onClick(action);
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
    }.width('100%').backgroundColor($r('app.color.zap_composer')).borderRadius(21).padding(8);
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
            Toggle({ type: ToggleType.Switch, isOn: this.pollMultiple }).onChange((value: boolean) => { this.pollMultiple = value; });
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
      Row({ space: 3 }) {
        this.composerButton($r('sys.symbol.plus'), '附件', () => {
          this.composerTray = this.composerTray === 'attachment' ? '' : 'attachment';
        });
        this.composerButton($r('sys.symbol.face_smiling'), '表情', () => {
          this.composerTray = this.composerTray === 'emoji' ? '' : 'emoji';
        });
        TextArea({ placeholder: '输入消息', text: this.draft })
          .layoutWeight(1).constraintSize({ minHeight: 42, maxHeight: 128 })
          .padding({ left: 4, right: 4, top: 9, bottom: 9 }).maxLength(4000).fontSize(16)
          .fontColor(BUBBLE_TEXT).placeholderColor(BUBBLE_META).backgroundColor(Color.Transparent)
          .onChange((value: string) => this.draft = value);
        if (this.draft.trim().length === 0 && !(this.photoPath.length > 0 && this.photoChat === this.selected)) {
          this.composerButton($r('sys.symbol.camera'), '拍照', () => {
            this.composerTray = '';
            void this.takePhoto();
          });
        } else {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.paperplane')).fontSize(20).fontColor(['#FFFFFF']);
          }.width(36).height(36).backgroundColor('#008069').accessibilityText(this.sending ? '发送中' : '发送')
            .enabled(this.status === 'online' && !this.sending && !this.preparingPhoto &&
              (this.draft.trim().length > 0 || (this.photoPath.length > 0 && this.photoChat === this.selected)))
            .onClick(() => { void this.send(); });
        }
      }.width('100%').padding({ left: 3, right: 5 }).alignItems(VerticalAlign.Bottom)
        .backgroundColor($r('app.color.zap_composer')).borderRadius(23)
        .border({ width: 1, color: $r('app.color.zap_bubble_body_border') });
      if (this.composerTray === 'attachment') {
        this.attachmentGrid();
      } else if (this.composerTray === 'emoji') {
        Scroll() {
          Row({ space: 5 }) {
            ForEach(['😀', '😂', '❤️', '👍', '🙏', '🎉', '😊', '🤔', '😢', '👀', '🔥', '✅', '🙌', '🤝'], (emoji: string) => {
              Button(emoji).width(42).height(38).fontSize(22).backgroundColor(Color.Transparent)
                .onClick(() => { this.draft = (this.draft + emoji).slice(0, 4000); });
            }, (emoji: string): string => emoji);
          }
        }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off);
      }
      if (['location', 'contact', 'document', 'poll', 'event'].includes(this.composerTray)) {
        this.attachmentEditor();
      }
    }.width('100%').padding({ left: 9, right: 9, top: 5, bottom: 7 })
      .backgroundColor($r('app.color.zap_chat_panel'));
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
                    .bindContextMenu(this.bubbleMenu(row.message), ResponseType.LongPress);
                }.width('100%').alignItems(VerticalAlign.Bottom)
                  .justifyContent(row.message.outgoing ? FlexAlign.End : FlexAlign.Start);
              }.width('100%');
            }
          }, (row: MessageRow): string =>
            JSON.stringify([row.message.id, row.message.outgoing, row.message.author, row.day,
              row.tailed, row.message.delivery, row.message.sender, row.message.groupDelivered, row.message.groupRead]));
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
    }.layoutWeight(1).width('100%').backgroundColor(this.chatBackdrop())
      .backgroundImage(this.wallpaperPicture || (this.wallpaperDoodles ? $r('app.media.zapfast_wallpaper') : ''),
        this.wallpaperPicture ? ImageRepeat.NoRepeat : ImageRepeat.XY)
      .backgroundImageSize(this.wallpaperPicture ? ImageSize.Cover : { width: 374, height: 666 })
      .onAreaChange((_previous: Area, current: Area) => {
        this.conversationWidth = Number(current.width);
      });
    if (this.feedback.length > 0) {
      Text(this.feedback).fontSize(13).fontColor('#855324').padding(6);
    }
    this.messageComposer();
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
      if (this.rootVisible() || this.selected.length > 0) {
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.rootVisible()) {
            // Keep the list mounted so its scroll position survives opening a chat.
            Column() {
              this.homeTabs();
            }.width('100%').height('100%')
              .visibility(this.selected.length === 0 && this.panel.length === 0 ? Visibility.Visible : Visibility.Hidden);
          }
          if (this.panel.length > 0) {
            this.shellPanel();
          } else if (this.selected.length > 0) {
            Column() {
              this.header();
              if (this.receiptInfo !== null) {
                this.messageInfo(this.receiptInfo);
              } else if (this.showingInfo) {
                this.chatInfo();
              } else {
                this.chat();
              }
            }.width('100%').height('100%').backgroundColor(PAPER);
          }
        }.layoutWeight(1).width('100%');
      } else if (this.openingLocal) {
        Column({ space: 12 }) {
          LoadingProgress().width(28).height(28).color(INK);
          Text('正在打开本地会话').fontSize(15).fontColor(MUTED);
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        this.header();
        this.pairing();
      }
    }.width('100%').height('100%')
      .backgroundColor(this.selected.length > 0 && this.panel.length === 0
        ? $r('app.color.zap_chat_panel') : WHITE)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
