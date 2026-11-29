import { KeyboardAvoidMode, SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { abilityAccessCtrl, bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { geoLocationManager } from '@kit.LocationKit';
import native from 'libwhatsaqq.so';
import { AvatarCache } from '../service/AvatarCache';
import { DARK_WALLPAPERS, LIGHT_WALLPAPERS } from '../service/Appearance';
import { APP_LANGUAGES, AppLanguage, AppStrings, readAppStrings, resolveAppLocale } from '../service/Localization';
import { ImageGlassSample, sampleImageGlass } from '../service/ImageGlass';
import { loadSessionKey } from '../service/SessionKey';
import { MessageLinkPart, messageLinkParts, youtubePlayback, youtubePreviews } from '../service/MessageLinks';
import { messageClock, messageDay, displayMessageDate } from '../service/MessageTime';
import { prepareVideo } from '../service/VideoPreparation';
import { ChatLocationCard, SharedLocation } from '../service/ChatLocationCard';
import { chatNotifications, NOTIFICATION_TARGET, NotificationTarget } from '../service/ChatNotifications';

const PAPER = $r('app.color.app_paper');
const IMMERSIVE_MATERIAL_API = 26;
const GLASS_AVAILABLE = deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API &&
  uiMaterial.isImmersiveMaterialSupported();
const HISTORY_LOOKAHEAD = 12;
const CHAT_SEARCH_DRAG = 14;
const HOME_INSET = 17;
const CALL_TAB = 0;
const CHAT_TAB = 1;
const PROFILE_TAB = 2;
const TAB_HEIGHTS: number[] = [48, 56, 64];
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
  private readonly tint: ResourceColor;

  constructor(primary: boolean, tint: ResourceColor = Color.Transparent) {
    this.primary = primary;
    this.tint = tint;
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
          materialColor: this.tint,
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

  private readonly tabHeight: number;
  private readonly showText: boolean;

  constructor(safeBottom: number, tabHeight: number, showText: boolean) {
    this.safeBottom = safeBottom;
    this.tabHeight = tabHeight;
    this.showText = showText;
  }
  applyNormalAttribute(tabs: TabsAttribute): void {
    if (deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API) {
      tabs.barOverlap(true).barFloatingStyle({
        barWidth: { smallBarWidth: this.showText ? 228 : 180, mediumBarWidth: this.showText ? 228 : 180,
          largeBarWidth: this.showText ? 228 : 180 },
        barSideMargin: 18,
        barBottomMargin: 10 + this.safeBottom,
        maskColor: Color.Transparent,
        systemMaterial: GLASS_AVAILABLE ? glass(uiMaterial.ImmersiveStyle.ULTRA_THIN) : undefined
      });
    } else {
      tabs.barHeight(this.tabHeight + this.safeBottom).barBackgroundColor(WHITE).divider({ strokeWidth: 1, color: LINE });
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

interface MessageReference {
  id: string;
  author: string;
  outgoing: boolean;
}

interface SharedContact {
  name: string;
  phone: string;
  number: string;
}

interface SharedPoll {
  title: string;
  options: string[];
  multiple: boolean;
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
  hasImage: boolean;
  imagePath: string;
  hasVideo: boolean;
  videoPath: string;
  videoPoster: string;
  videoSeconds: number;
  location?: SharedLocation;
  contacts?: SharedContact[];
  poll?: SharedPoll;
}

function structuredMessageKey(message: ChatMessage): string {
  if (message.location || message.contacts || message.poll) {
    return JSON.stringify([message.location, message.contacts, message.poll]);
  }
  return '';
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
        if (previous[oldIndex].videoPath !== next[index].videoPath ||
          previous[oldIndex].videoPoster !== next[index].videoPoster ||
          previous[oldIndex].hasVideo !== next[index].hasVideo || previous[oldIndex].videoSeconds !== next[index].videoSeconds ||
          previous[oldIndex].imagePath !== next[index].imagePath || previous[oldIndex].hasImage !== next[index].hasImage || previous[oldIndex].delivery !== next[index].delivery || previous[oldIndex].reaction !== next[index].reaction || previous[oldIndex].editedAt !== next[index].editedAt || previous[oldIndex].sender !== next[index].sender ||
          previous[oldIndex].groupDelivered !== next[index].groupDelivered || previous[oldIndex].groupRead !== next[index].groupRead ||
          structuredMessageKey(previous[oldIndex]) !== structuredMessageKey(next[index])) {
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

interface ShellSnapshot {
  calls: CallEntry[];
  callsState: string;
  favorites: string[];
  lists: ChatList[];
  profileSaveState: string;
  contacts: DirectoryEntry[];
  messageActionState: string;
  composeState: string;
  composeChat: string;
}

interface VideoLoad {
  chat: string;
  id: string;
  state: string;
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
  videoLoad: VideoLoad | null;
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
  @StorageLink(NOTIFICATION_TARGET) @Watch('openNotificationChat') private notificationTarget: string = '';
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
  @StorageLink('whatsaqqKeyboardHeight') private keyboardHeight: number = 0;
  @StorageLink('whatsaqqColorMode') private systemColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  @State private lightWallpaperColor: string = '';
  @State private darkWallpaperColor: string = '';
  @State private wallpaperDoodles: boolean = true;
  @State private wallpaperPicture: string = '';
  @State private tab: number = CHAT_TAB;
  @State private tabHeight: number = 56;
  @State private showTabText: boolean = true;
  @State private appLanguage: string = 'system';
  @State private appLocale: string = resolveAppLocale('system');
  @State private appStrings: AppStrings = {};
  @State private languageReady: boolean = false;
  private languageRevision: number = 0;
  @State private category: number = 0;
  @State private listFilter: string = '';
  @State private panel: string = '';
  @State private calls: CallEntry[] = [];
  @State private callsState: string = 'idle';
  @State private favorites: string[] = [];
  @State private lists: ChatList[] = [];
  @State private contacts: DirectoryEntry[] = [];
  @State private settingsQuery: string = '';
  @State private profileName: string = '';
  @State private profileSaveState: string = 'idle';
  @State private favoriteCallsOnly: boolean = false;
  @State private composeState: string = 'idle';
  @State private composeNumber: string = '';
  @State private composeMode: string = 'directory';
  @State private composeName: string = '';
  @State private composeMembers: string[] = [];
  @State private composeSearch: string = '';
  @State private photoPath: string = '';
  @State private photoIsVideo: boolean = false;
  @State private viewingImage: string = '';
  @State private viewingVideo: ChatMessage | null = null;
  @State private videoMenuKey: string = '';
  @State private videoState: string = 'idle';
  @State private videoPosition: number = 0;
  @State private videoDuration: number = 0;
  @State private videoPlaying: boolean = false;
  @State private videoPrepared: boolean = false;
  private videoScrubbing: boolean = false;
  private readonly videoController: VideoController = new VideoController();
  @State private imageZoom: number = 1;
  @State private imageX: number = 0;
  @State private imageY: number = 0;
  @State private savingImage: boolean = false;
  @State private imageFeedback: string = '';
  @State private imageGlassTint: string = '#80A0A9AF';
  @State private imageMenuVisible: boolean = false;
  private viewingMessage: ChatMessage | null = null;
  private imageGlassSample: ImageGlassSample | null = null;
  private imageTapBlocked: boolean = false;
  private imageTouchX: number = 0;
  private imageTouchY: number = 0;
  private readonly imageTouches: Set<number> = new Set();
  private imageZoomStart: number = 1;
  private imagePanX: number = 0;
  private imagePanY: number = 0;
  private imageViewportWidth: number = 0;
  private imageViewportHeight: number = 0;
  private readonly requestedImages: Map<string, number> = new Map();
  private mediaPickerPending: boolean = false;
  @State private photoChat: string = '';
  @State private preparingPhoto: boolean = false;
  @State private composerTray: string = '';
  @State private attachmentText: string = '';
  @State private attachmentDetail: string = '';
  @State private locating: boolean = false;
  @State private locationError: string = '';
  private locationRequest: number = 0;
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
  @State private editingMessage: ChatMessage | null = null;
  private draftBeforeEdit: string = '';
  private readonly composerController: TextAreaController = new TextAreaController();
  @State private forwardingSearch: string = '';
  @State private selectedCall: CallEntry | null = null;
  @State private listName: string = '';
  @State private listMembers: string[] = [];
  @State private showLatest: boolean = false;
  @State private compactTitle: boolean[] = [false, false, false];
  @State private chatInputInset: number = 56;
  @State private composerWidth: number = 0;
  @State private historyStatus: string = 'idle';
  @State private moreLocal: boolean = false;
  @State private localReady: boolean = false;
  @State private historyWriteFailed: boolean = false;
  @State private historyBackfill: number = 0;
  @State private appVersion: string = '';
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
  private readonly callsScroller: Scroller = new Scroller();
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
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE_WITH_CARET);
    if (!this.appearanceLoaded) {
      this.appearanceLoaded = true;
      void this.loadAppearance();
      void this.loadLanguage();
      void this.loadAppVersion();
    }
    if (this.appLanguage === 'system' && this.appLocale !== resolveAppLocale('system')) {
      void this.applyLanguage('system', false);
    }
    if (!native || typeof native.snapshot !== 'function') {
      this.status = 'native_error';
      this.feedback = this.tr('无法加载消息核心。');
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
    if (this.viewingVideo !== null) {
      this.closeVideo();
      return true;
    }
    if (this.viewingImage.length > 0) {
      if (this.imageMenuVisible) {
        this.imageMenuVisible = false;
      } else {
        this.closeImage();
      }
      return true;
    }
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
      if (this.tab === CHAT_TAB && this.showArchived) {
        this.showArchived = false;
        this.resetChatSearch();
        return true;
      }
      return false;
    }
    if (this.composerTray.length > 0) {
      this.dismissComposerTray();
    } else if (this.editingMessage !== null) {
      this.finishInlineEdit();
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
    chatNotifications.setView(this.accountPhone || this.accountLid, this.selected, this.tr('收到新消息'));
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
        this.feedback = snapshot.sendFailed ? this.tr('发送未确认，请核对会话后再试。') : '';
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
      if (!snapshot.sendFailed && this.lastSentChat.length > 0 && this.lastSentChat === this.selected) {
        const chat = this.lastSentChat;
        this.showLatest = false;
        setTimeout(() => {
          if (this.selected === chat && this.chatListMounted) {
            this.scrollToLatest();
          }
        }, 75);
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
      this.tabController.changeIndex(CHAT_TAB);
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
    this.contacts = snapshot.shell.contacts;
    if (this.panel === 'profile-edit' && this.profileSaveState === 'loading') {
      this.profileSaveState = snapshot.shell.profileSaveState;
      if (this.profileSaveState === 'ready') {
        this.panel = '';
      }
    }
    if (this.messageActionState === 'loading' && snapshot.shell.messageActionState !== 'loading') {
      this.messageActionState = snapshot.shell.messageActionState;
      if (this.messageActionState === 'ready' && this.editingMessage !== null) {
        this.finishInlineEdit();
      } else if (this.messageActionState === 'ready' && this.messageActionTarget !== null && this.isMessageActionPanel()) {
        this.closePanel();
      } else if (this.messageActionState === 'failed' && this.selected.length > 0 && !this.isMessageActionPanel()) {
        this.getUIContext().getPromptAction().showToast({ message: this.tr('消息操作未确认，请稍后重试。') });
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
    this.openNotificationChat();
    if (snapshot.view === this.selected) {
      this.historyStatus = snapshot.historyStatus;
      this.moreLocal = snapshot.moreLocal;
      this.updateMessages(snapshot.messages);
      this.updateVideo(snapshot);
      if (cameOnline && this.selected.length > 0 && !snapshot.moreLocal
        && snapshot.historyStatus !== 'loading') {
        this.loadHistory(false);
      }
    }
  }

  private localizeMediaPreview(text: string): string {
    const match = /^\[(图片|视频|语音|文件|贴纸|联系人|通话|位置|投票|活动)\]/.exec(text);
    if (match === null) {
      return text;
    }
    return '[' + this.tr(match[1]) + ']' + text.slice(match[0].length);
  }

  private chatRow(chat: RecentChat): ChatRow {
    const own = chat.id === this.accountPhone || chat.id === this.accountLid;
    return {
      id: chat.id,
      title: own ? (this.accountName ? this.tr('{0}（你）', this.accountName) : this.tr('给自己发消息'))
        : chat.title.trim().replace(/^[~～]\s*/, '') || this.chatTitle(chat.id),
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
    if (index === CALL_TAB && (force || !this.askedForCalls) && native.shellAction('calls', '')) {
      this.askedForCalls = true;
    }
  }

  private loadFavorites(): void {
    if (this.status === 'online' && !this.askedForFavorites && native.shellAction('favorites', '')) {
      this.askedForFavorites = true;
    }
  }

  private isMessageActionPanel(): boolean {
    return this.panel === 'message-forward' || this.panel === 'reaction-picker';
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
    this.photoIsVideo = false;
    if (path.length > 0) {
      void fileIo.unlink(path).catch(() => {});
    }
  }

  private async takePhoto(): Promise<void> {
    if (this.mediaPickerPending || this.sending || this.preparingPhoto) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const chat = this.selected;
    this.mediaPickerPending = true;
    let result: cameraPicker.PickerResult;
    try {
      const profile: cameraPicker.PickerProfile = { cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK };
      result = await cameraPicker.pick(context,
        [cameraPicker.PickerMediaType.PHOTO, cameraPicker.PickerMediaType.VIDEO], profile);
    } catch (error) {
      hilog.warn(0, 'WhatsAqq', 'Camera picker failed (%{public}d)', (error as BusinessError).code);
      this.feedback = this.tr('无法打开系统相机，请重试。');
      if (chat.length === 0) {
        this.cameraError = this.feedback;
        this.panel = 'camera';
      }
      this.mediaPickerPending = false;
      return;
    }
    const video = result.mediaType === cameraPicker.PickerMediaType.VIDEO;
    try {
      if (result.resultCode !== 0 || this.selected !== chat) {
        return;
      }
      if (!result.resultUri || !await this.stageMedia(result.resultUri, chat, video)) {
        this.feedback = video ? this.tr('无法读取选中的视频。') : this.tr('未能读取刚拍摄的照片，请重拍。');
        if (chat.length === 0) {
          this.cameraError = this.feedback;
          this.panel = 'camera';
        }
        return;
      }
      this.composerTray = '';
      if (chat.length === 0) {
        this.beginCompose();
      }
    } catch (error) {
      hilog.warn(0, 'WhatsAqq', 'Camera image staging failed (%{public}d)', (error as BusinessError).code);
      this.feedback = video ? this.tr('无法读取选中的视频。') : this.tr('未能读取刚拍摄的照片，请重拍。');
      if (chat.length === 0) {
        this.cameraError = this.feedback;
        this.panel = 'camera';
      }
    } finally {
      this.mediaPickerPending = false;
    }
  }

  private async choosePhoto(video: boolean = false): Promise<void> {
    if (this.mediaPickerPending) {
      return;
    }
    const chat = this.selected;
    this.mediaPickerPending = true;
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = video ? photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE : photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const selection = await new photoAccessHelper.PhotoViewPicker().select(options);
      if (selection.photoUris.length > 0 && this.selected === chat) {
        await this.stageMedia(selection.photoUris[0], chat, video);
      }
    } catch (_) {
      this.feedback = video ? this.tr('无法读取选中的视频。') : this.tr('无法读取选中的照片。');
    } finally {
      this.mediaPickerPending = false;
    }
  }

  private async stageMedia(uri: string, chat: string, video: boolean): Promise<boolean> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const path = context.cacheDir + '/attachment-' + Date.now().toString() + (video ? '.video' : '.jpg');
    let keep = false;
    try {
      const source = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const size = (await fileIo.stat(source.fd)).size;
        if (size <= 0) {
          this.feedback = video ? this.tr('视频内容为空。') : this.tr('照片内容为空。');
          return false;
        }
        await fileIo.copyFile(source.fd, path);
      } finally {
        await fileIo.close(source);
      }
      if (this.selected === chat) {
        this.clearPhoto();
        this.photoPath = path;
        this.photoChat = chat;
        this.photoIsVideo = video;
        this.feedback = '';
        keep = true;
      }
      return keep;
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
    } else if (kind === 'location') {
      void this.locateAttachment();
    }
  }

  private async locateAttachment(): Promise<void> {
    const chat = this.selected;
    const request = ++this.locationRequest;
    const isCurrent = (): boolean => this.selected === chat && this.composerTray === 'location' &&
      request === this.locationRequest;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.locating = true;
    this.locationError = '';
    try {
      const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
        ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION']);
      if (!isCurrent()) {
        return;
      }
      if (result.authResults[0] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED &&
        result.authResults[1] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        this.locationError = this.tr('请在系统设置中允许定位。');
        return;
      }
      if (!geoLocationManager.isLocationEnabled()) {
        this.locationError = this.tr('请在系统设置中开启定位服务。');
        return;
      }
      const location = await geoLocationManager.getCurrentLocation({
        locatingPriority: geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
        locatingTimeoutMs: 10000
      });
      if (isCurrent()) {
        this.attachmentText = location.latitude.toFixed(6);
        this.attachmentDetail = location.longitude.toFixed(6);
      }
    } catch (_) {
      if (isCurrent()) {
        this.locationError = this.tr('无法获取当前位置，请重试。');
      }
    } finally {
      if (request === this.locationRequest) {
        this.locating = false;
      }
    }
  }

  private queueAttachment(payload: string, bytes: Uint8Array = new Uint8Array(0)): void {
    if (this.sending || !native.sendAttachment(this.selected, payload, bytes)) {
      this.feedback = this.tr('无法发送附件，请检查输入和连接。');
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
        this.documentName = decodeURIComponent(uri.split('/').pop() ?? this.tr('文档')).slice(0, 230);
      }
    } catch (_) {
      this.feedback = this.tr('无法打开文件选择器。');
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
          this.feedback = this.tr('请选择 25 MB 以内的非空文档。');
          return;
        }
        const buffer = new ArrayBuffer(size);
        const read = await fileIo.read(file.fd, buffer);
        if (read !== size) {
          this.feedback = this.tr('未能完整读取文件，请重新选择。');
        } else if (this.selected === chat && this.documentUri === uri) {
          this.queueAttachment(JSON.stringify({ kind: 'document', name: this.documentName }), new Uint8Array(buffer));
        }
      } finally {
        await fileIo.close(file);
      }
    } catch (_) {
      this.feedback = this.tr('无法读取选中的文档。');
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
        this.feedback = this.tr('请输入有效的纬度和经度。');
        return;
      }
      this.queueAttachment(JSON.stringify({ kind: 'location', latitude: latitude, longitude: longitude }));
    } else if (this.composerTray === 'poll') {
      const options = this.attachmentDetail.split('\n').map((item: string): string => item.trim())
        .filter((item: string): boolean => item.length > 0);
      if (!title || options.length < 2 || options.length > 12 || new Set(options).size !== options.length) {
        this.feedback = this.tr('请输入投票问题和 2 至 12 个不同的选项。');
        return;
      }
      this.queueAttachment(JSON.stringify({ kind: 'poll', title: title, options: options, multiple: this.pollMultiple }));
    } else if (this.composerTray === 'contact' && this.contactToShare !== null) {
      this.queueAttachment(JSON.stringify({
        kind: 'contact', name: this.contactToShare.title, number: this.contactToShare.id.split('@')[0]
      }));

    }
  }

  private startReply(message: ChatMessage): void {
    if (this.selected !== message.chat) {
      return;
    }
    this.finishInlineEdit();
    this.replyTo = message;
    this.replyDrafts.set(message.chat, message);
    this.composerTray = '';
    setTimeout(() => {
      if (!this.panel && this.selected === message.chat && this.replyTo?.id === message.id) {
        this.getUIContext().getFocusController().requestFocus('chat-composer-input');
      }
    }, 80);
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
      this.tabController.changeIndex(CHAT_TAB);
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

  private callTitle(id: string): string {
    return this.chats.find((chat: ChatRow): boolean => chat.id === id)?.title
      || this.contacts.find((contact: DirectoryEntry): boolean => contact.id === id)?.title || this.chatTitle(id);
  }

  private callKind(call: CallEntry): string {
    return (call.direction === 'outgoing' ? this.tr('呼出') : call.direction === 'missed' ? this.tr('未接') : this.tr('来电')) +
      (call.video ? this.tr(' · 视频') : this.tr(' · 语音'));
  }

  private chatTitle(id: string): string {
    const fallback = id.split('@')[0];
    return id.endsWith('@g.us') ? this.tr('群聊 · {0}', fallback.slice(-6)) : fallback;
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
      this.feedback = this.tr('无法检查本地会话。');
    } finally {
      if (this.status !== 'connecting') {
        this.openingLocal = false;
      }
    }
  }

  private async connect(): Promise<void> {
    const number = this.phone.trim().replace(/[+ ()-]/g, '');
    if (number.length > 0 && !/^[0-9]{7,15}$/.test(number)) {
      this.feedback = this.tr('请输入带国家或地区码的手机号。');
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
          this.feedback = this.tr('无法启动连接，请重试。');
        } else {
          this.phone = '';
          this.refresh();
        }
      } finally {
        key.fill(0);
      }
    } catch (_) {
      this.feedback = this.tr('无法读取或创建安全会话，请检查设备解锁状态。');
    } finally {
      this.starting = false;
    }
  }

  private openNotificationChat(): void {
    if (!this.notificationTarget || (!this.accountPhone && !this.accountLid)) {
      return;
    }
    const target = JSON.parse(this.notificationTarget) as NotificationTarget;
    if (target.account !== this.accountPhone && target.account !== this.accountLid) {
      this.notificationTarget = '';
      return;
    }
    const chat = this.chats.find((entry: ChatRow): boolean => entry.id === target.chat);
    if (chat !== undefined) {
      this.notificationTarget = '';
      this.panel = '';
      this.openChat(chat);
    }
  }

  private async configureNotifications(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await chatNotifications.configure(context);
    } catch (_) {
      // The user can dismiss the system authorization dialog.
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
    chatNotifications.setView(this.accountPhone || this.accountLid, this.selected, this.tr('收到新消息'));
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
      case 'loading': return this.tr('正在加载历史消息…');
      case 'received': return this.tr('已收到 iPhone 的历史同步');
      case 'empty': return this.tr('iPhone 未返回可显示的消息');
      case 'unavailable': return this.tr('iPhone 没有再提供更早的消息');
      case 'timeout': return this.tr('暂未收到 iPhone 的历史消息');
      case 'failed': return this.tr('历史消息加载失败');
      case 'offline': return this.tr('连接后可向 iPhone 请求历史消息');
      default: return this.tr('历史消息尚未同步');
    }
  }

  private closeChat(): void {
    this.videoMenuKey = '';
    this.finishInlineEdit();
    this.chatListMounted = false;
    this.showLatest = false;
    this.drafts.set(this.selected, this.draft);
    this.selected = '';
    chatNotifications.setView(this.accountPhone || this.accountLid, '', this.tr('收到新消息'));
    this.updateMessages([]);
    this.feedback = '';
    native.loadChat('', false);
  }

  private async send(): Promise<void> {
    if (this.editingMessage !== null) {
      if (this.draft.trim() && this.draft !== this.editingMessage.text) {
        this.requestMessageAction('message-edit', this.editingMessage, this.draft);
      }
      return;
    }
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
        if (this.photoIsVideo) {
          queued = await this.queueVideo(path, chat, text, target);
        } else {
          const bytes = await this.encodePhoto(path);
          if (this.selected === chat && this.photoPath === path) {
            queued = native.sendPhoto(chat, text, bytes, reply);
          }
        }
      } catch (error) {
        this.feedback = (error as Error).message === 'Video exceeds upload limit'
          ? this.tr('转换后的视频超过 64 MB，请选一段更短的视频。')
          : this.photoIsVideo ? this.tr('无法转换此视频，请试试相册里的另一段视频。') : this.tr('无法读取这张照片。');
        return;
      } finally {
        this.preparingPhoto = false;
      }
    } else {
      queued = reply.length > 0 ? native.sendReply(chat, text, reply) : native.send(chat, text);
    }
    if (!queued) {
      this.feedback = this.tr('当前无法发送，请检查连接。');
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

  private async queueVideo(path: string, chat: string, caption: string, target: ChatMessage | null): Promise<boolean> {
    const prepared = await prepareVideo(path, path + '.mp4', () => {
      this.feedback = this.tr('正在转换视频…');
    });
    const reply: MessageReference | null = target === null ? null : {
      id: target.id, author: target.author, outgoing: target.outgoing
    };
    return this.selected === chat && this.photoPath === path && native.sendAttachment(chat,
      JSON.stringify({ kind: 'video', caption: caption, duration: prepared.duration,
        width: prepared.width, height: prepared.height, thumbnail: prepared.thumbnail, reply: reply }), prepared.bytes);
  }

  private async encodePhoto(path: string, resize: boolean = true): Promise<Uint8Array> {
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    const source = image.createImageSource(file.fd);
    const packer = image.createImagePacker();
    try {
      const info = await source.getImageInfo();
      const scale = resize ? Math.min(1, 1600 / Math.max(info.size.width, info.size.height)) : 1;
      const pixels = await source.createPixelMap({ desiredSize: {
        width: Math.max(1, Math.round(info.size.width * scale)),
        height: Math.max(1, Math.round(info.size.height * scale))
      } });
      try {
        return new Uint8Array(await packer.packing(pixels, { format: 'image/jpeg', quality: resize ? 88 : 98 }));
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
      case 'online': return this.tr('已连接');
      case 'pairing': return this.tr('等待关联');
      case 'connecting': return this.tr('连接中');
      case 'reconnecting': return this.tr('正在重连');
      case 'syncing': return this.tr('正在同步');
      case 'connection_retry': return this.tr('WhatsApp 连接超时，正在重试');
      case 'unlinked': return this.tr('关联已失效');
      case 'native_error': return this.tr('消息核心不可用');
      case 'storage_error': return this.tr('无法打开加密会话');
      case 'connection_error': return this.tr('连接启动失败');
      case 'stopping': return this.tr('正在结束连接');
      case 'stopped': return this.tr('连接已结束');
      default: return this.tr('尚未连接');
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

  private displayDay(timestamp: number): string {
    const day = messageDay(timestamp);
    return day === '今天' || day === '昨天' ? this.tr(day) : displayMessageDate(timestamp, this.appLocale);
  }

  private conversationTime(timestamp: number): string {
    return messageDay(timestamp) === '今天' ? messageClock(timestamp, this.appLocale) : this.displayDay(timestamp);
  }

  private tr(key: string, value: string = ''): string {
    const label = this.appStrings[key] ?? key;
    return value === '' ? label : label.replace('{0}', value);
  }

  private async loadLanguage(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const store = await preferences.getPreferences(context, 'appLanguage');
      const saved = await store.get('language', 'system');
      if (typeof saved === 'string' && APP_LANGUAGES.some((item: AppLanguage): boolean => item.tag === saved)) {
        await this.applyLanguage(saved, false);
      }
    } catch (_) {
      await this.applyLanguage('system', false);
    } finally {
      this.languageReady = true;
    }
  }

  private async applyLanguage(choice: string, persist: boolean): Promise<void> {
    const revision = ++this.languageRevision;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const locale = resolveAppLocale(choice);
    try {
      const strings = await readAppStrings(context, locale);
      if (revision !== this.languageRevision) {
        return;
      }
      this.appStrings = strings;
      this.appLanguage = choice;
      this.appLocale = locale;
      this.feedback = '';
      if (this.revision > 0) {
        this.revision = 0;
        this.refresh();
      }
      if (persist) {
        const store = await preferences.getPreferences(context, 'appLanguage');
        if (revision === this.languageRevision) {
          await store.put('language', choice);
          await store.flush();
        }
      }
    } catch (_) {
      this.feedback = this.tr('应用语言未能保存。');
    }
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
      const tabHeight = await store.get('tabHeight', 56);
      this.tabHeight = typeof tabHeight === 'number' && TAB_HEIGHTS.includes(tabHeight) ? tabHeight : 56;
      this.showTabText = await store.get('showTabText', true) === true;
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
      await store.put('tabHeight', this.tabHeight);
      await store.put('showTabText', this.showTabText);
      await store.put('lightWallpaperColor', this.lightWallpaperColor);
      await store.put('darkWallpaperColor', this.darkWallpaperColor);
      await store.put('wallpaperDoodles', this.wallpaperDoodles);
      await store.put('wallpaperPicture', this.wallpaperPicture.length > 0);
      await store.flush();
    } catch (_) {
      this.feedback = this.tr('外观设置暂未保存。');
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
      this.feedback = this.tr('无法读取选中的背景图片。');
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

  private wallpaperTint(): string {
    const dark = this.appearanceTheme === 'dark' || (this.appearanceTheme !== 'light' &&
      this.systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    return dark ? this.darkWallpaperColor : this.lightWallpaperColor;
  }

  private chatBackdrop(): ResourceColor {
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
      return message.sender.trim().replace(/^[~～]\s*/, '');
    }
    if (message.author.endsWith('@s.whatsapp.net')) {
      return '+' + message.author.split('@')[0];
    }
    return this.tr('群成员');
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
      .accessibilityText(stage >= 3 ? this.tr('已读') : stage === 2 ? this.tr('已送达') :
        stage === 1 ? this.tr('已发送') : this.tr('已同步，送达回执未同步'));
  }

  private compactMessage(message: ChatMessage): boolean {
    if (message.text.includes('\n') || this.conversationWidth <= 0 || message.timestamp <= 0 ||
      youtubePreviews(message.text).length > 0) {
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
        Text(this.tr('已编辑')).fontSize(10).fontColor(BUBBLE_META).maxLines(1);
      }
      if (message.timestamp > 0) {
        Text(messageClock(message.timestamp, this.appLocale)).fontSize(11).fontColor(BUBBLE_META).maxLines(1);
      }
      if (message.outgoing) {
        Row() { this.delivery(message.delivery); }.onClick(() => { this.receiptInfo = message; });
      }
    }.alignItems(VerticalAlign.Center);
  }

  private async openMessageLink(target: string): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      if (target.startsWith('https://')) {
        try {
          await context.openLink(target, { appLinkingOnly: false });
          return;
        } catch (_) {
          // A device without an App Linking handler can still hand the URL to its browser.
        }
      } else if (!target.startsWith('http://')) {
        return;
      }
      await context.startAbility({ action: 'ohos.want.action.viewData', uri: target, entities: ['entity.system.browsable'] });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: this.tr('无法打开链接。') });
    }
  }

  @Builder
  private linkedMessageText(text: string, color: ResourceColor) {
    Text() {
      ForEach(messageLinkParts(text), (part: MessageLinkPart) => {
        if (part.target) {
          Span(part.text).fontColor(READ_TICK).decoration({ type: TextDecorationType.Underline })
            .onClick(() => { void this.openMessageLink(part.target); });
        } else {
          Span(part.text);
        }
      }, (_part: MessageLinkPart, index: number): string => index.toString());
    }.fontSize(16).fontColor(color);
  }

  @Builder
  private messageYoutubePreviews(text: string) {
    ForEach(youtubePreviews(text), (part: MessageLinkPart) => {
      Button({ type: ButtonType.Normal, stateEffect: false }) {
        Stack() {
          Text('YouTube').fontSize(16).fontColor(Color.White);
          Image('https://i.ytimg.com/vi/' + part.videoId + '/hqdefault.jpg')
            .width('100%').height('100%').objectFit(ImageFit.Cover).alt('YouTube');
          Circle({ width: 42, height: 42 }).fill('#CC151A1E');
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(21).fontColor([Color.White]);
        }.width('100%').height('100%').hitTestBehavior(HitTestMode.None);
      }.width(224).constraintSize({ maxWidth: '100%' }).aspectRatio(16 / 9)
        .padding(0).clip(true).borderRadius(10).backgroundColor('#253137')
        .accessibilityText(this.tr('在 YouTube 播放'))
        .onClick(() => { void this.openMessageLink(youtubePlayback(part)); });
    }, (part: MessageLinkPart): string => part.videoId);
  }

  @Builder
  private bubbleText(message: ChatMessage) {
    this.linkedMessageText(this.localizeMediaPreview(message.text), this.appearanceTheme === 'messages'
      ? message.outgoing ? $r('app.color.zap_messages_ink') : $r('app.color.zap_messages_text')
      : BUBBLE_TEXT);
  }

  @Builder
  private header() {
    this.titleBar(() => { this.chatHeaderContent(); }, 58);
  }

  private showCallUnavailable(kind: string): void {
    this.getUIContext().getPromptAction().showToast({ message: kind === 'video' ? this.tr('鸿蒙版暂不支持视频通话') : this.tr('鸿蒙版暂不支持语音通话') });
  }

  @Builder
  private chatHeaderContent() {
    Row({ space: 7 }) {
      if (this.selected.length > 0) {
        this.iconButton($r('sys.symbol.chevron_left'),
          this.showingInfo || this.receiptInfo !== null ? this.tr('返回消息') : this.tr('返回会话列表'), () => {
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
              Text(this.status !== 'online' ? this.connectionLabel() : this.selected.endsWith('@g.us') ? this.tr('群聊') : this.tr('会话信息'))
                .fontSize(11).fontColor(BUBBLE_META).maxLines(1);
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          }.padding({ left: 4, right: 11 });
        }.height(40).layoutWeight(1).borderRadius(20).clip(true).attributeModifier(this.headerMaterial)
          .onClick(() => this.openChatInfo()).accessibilityText(this.tr('{0}，会话信息', this.title));
        if (this.receiptInfo === null && !this.showingInfo &&
          this.selected !== this.accountPhone && this.selected !== this.accountLid) {
          this.iconButton($r('sys.symbol.video'), this.tr('视频通话'), () => this.showCallUnavailable('video'));
          this.iconButton($r('sys.symbol.phone'), this.tr('语音通话'), () => this.showCallUnavailable('voice'));
        }
      } else {
        Text('WhatsAqq').fontSize(23).fontWeight(FontWeight.Bold).fontColor(INK);
      }
    }.width('100%').padding({ left: 14, right: 16, top: 9, bottom: 9 });
  }

  private contactQrPhone(): string {
    return this.accountPhone.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
  }

  @Builder
  private qrTile(payload: string) {
    Column() {
      QRCode(payload).width(218).height(218).color('#111B21').backgroundColor(Color.White);
    }.padding(18).backgroundColor(Color.White).borderRadius(24);
  }

  @Builder
  private contactQrCard() {
    Column({ space: 16 }) {
      Column({ space: 9 }) {
        this.avatar(this.accountName || 'WA', 64, this.accountPhone || this.accountLid);
        Text(this.accountName || this.tr('WhatsApp 账号')).fontSize(23).fontWeight(FontWeight.Bold)
          .fontColor(INK).textAlign(TextAlign.Center);
        Text('+' + this.contactQrPhone()).fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center);
        this.qrTile('https://wa.me/' + this.contactQrPhone());
      }.padding({ top: 21, bottom: 14, left: 14, right: 14 }).width('100%').constraintSize({ maxWidth: 340 })
        .backgroundColor(PAPER).borderRadius(28);
      Text(this.tr('扫码在 WhatsApp 上发消息给我。')).fontSize(15).fontColor(MUTED).textAlign(TextAlign.Center);
    }.width('100%').padding({ left: 18, right: 18, top: 16, bottom: 24 });
  }

  @Builder
  private pairing() {
    Scroll() {
      Column({ space: 16 }) {
        Text(this.tr('关联设备')).fontSize(30).fontWeight(FontWeight.Bold).fontColor(INK);
        Text(this.tr('在主设备打开 WhatsApp → 已关联设备 → 关联设备。'))
          .fontSize(16).fontColor(MUTED).textAlign(TextAlign.Center);
        if (this.qr.length > 0) {
          this.qrTile(this.qr);
          Text(this.tr('用主设备扫描此二维码')).fontSize(14).fontColor(MUTED);
        }
        if (this.code.length > 0) {
          Text(this.code).fontSize(30).fontWeight(FontWeight.Bold).fontColor(INK);
          Text(this.tr('在主设备选择使用手机号关联，然后输入配对码。'))
            .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center);
        }
        if (this.pairingError) {
          Text(this.tr('配对码不可用，可以继续扫码。')).fontColor(MUTED);
        }
        if (this.canConnect()) {
          TextInput({ placeholder: this.tr('手机号含国际区号（可选）'), text: this.phone })
            .type(InputType.PhoneNumber)
            .maxLength(24)
            .onChange((value: string) => this.phone = value)
            .width('100%').backgroundColor(PAPER);
          Button(this.starting ? this.tr('正在打开安全会话') : this.tr('连接 WhatsApp'))
            .enabled(!this.starting)
            .backgroundColor(INK).fontColor(WHITE).width('100%')
            .onClick(() => { void this.connect(); });
          Text(this.tr('非官方关联客户端。请使用测试账号验证。')).fontSize(13).fontColor(MUTED);
        }
        if (this.status === 'connecting') {
          Text(this.tr('正在连接 WhatsApp')).fontSize(14).fontColor(MUTED);
        }
        if (!this.canConnect() && this.status !== 'stopping') {
          Button(this.tr('结束本次关联'))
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
      Text(this.tr('已归档')).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium).layoutWeight(1);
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
        this.iconButton($r('sys.symbol.chevron_left'), this.tr('返回全部会话'), () => {
          this.showArchived = false;
          this.resetChatSearch();
        });
      } else {
        this.iconButton(null, this.tr('会话菜单'), () => { this.panel = 'chat-menu'; });
        Blank();
        this.iconButton($r('sys.symbol.camera'), this.tr('相机'), () => { void this.takePhoto(); });
        this.iconButton($r('sys.symbol.plus'), this.tr('新对话'), () => this.beginCompose(), true);
      }
    }.width('100%');
  }

  @Builder
  private conversationList() {
    Stack({ alignContent: Alignment.Top }) {
      List({ scroller: this.conversationScroller }) {
        ListItem() {
          Column({ space: 12 }) {
            this.pageHeading(this.showArchived ? this.tr('已归档') : this.tr('会话'),
              this.status === 'connecting' && this.localReady ? '' :
                this.status !== 'online' ? this.connectionLabel() : this.historyBackfill > 0 ? this.tr('同步历史中') : '');
            if (this.historyWriteFailed) {
              Text(this.tr('最新会话暂未写入本机。')).fontSize(13).fontColor('#855324');
            }
            if (this.chatSearchVisible) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([MUTED]);
                TextInput({ placeholder: this.tr('搜索会话'), text: this.search })
                  .type(InputType.Normal).layoutWeight(1).height(42).fontSize(15)
                  .padding({ left: 0, right: 10 })
                  .fontColor(INK).placeholderColor(MUTED).backgroundColor(Color.Transparent)
                  .onChange((value: string) => this.search = value);
              }.width('100%').height(44).padding({ left: 14 }).backgroundColor(PAPER).borderRadius(22);
            }
            if (!this.showArchived) {
              Scroll() {
                Row({ space: 7 }) {
                  this.chip(this.tr('全部'), this.category === 0, () => this.pickCategory(0));
                  this.chip(this.tr('未读'), this.category === 1, () => this.pickCategory(1));
                  this.chip(this.tr('收藏'), this.category === 2, () => this.pickCategory(2));
                  this.chip(this.tr('群组'), this.category === 3, () => this.pickCategory(3));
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
                  Text(this.conversationTime(chat.timestamp)).fontSize(12).fontColor(chat.unread > 0 ? READ_TICK : MUTED);
                }.width('100%');
                Row({ space: 8 }) {
                  if (chat.previewOutgoing) {
                    this.delivery(chat.previewDelivery);
                  }
                  Text(this.localizeMediaPreview(chat.preview)).fontSize(14).fontColor(MUTED).layoutWeight(1).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (chat.unread > 0) {
                    Text(chat.unread.toString()).fontSize(11).fontColor(WHITE).fontWeight(FontWeight.Bold)
                      .height(20).constraintSize({ minWidth: 20 }).padding({ left: 5, right: 5 })
                      .textAlign(TextAlign.Center).backgroundColor(INK).borderRadius(10)
                      .accessibilityText(this.tr('未读消息数：{0}', chat.unread.toString()));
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
            Text(this.search.trim().length > 0 ? this.tr('没有匹配的会话') :
              this.category === 1 ? this.tr('没有未读会话') : this.category === 2 ? this.tr('没有收藏会话') : this.tr('暂无会话'))
              .width('100%').textAlign(TextAlign.Center).fontSize(15).fontColor(MUTED).padding(26);
          }
        }
      }.height('100%').width('100%').padding({ left: 8, right: 8 })
        .contentStartOffset(HOME_ACTION_HEIGHT + this.topInset())
        .onDidScroll(() => this.updateCompactTitle(CHAT_TAB, this.conversationScroller))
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
      this.homeActions(() => { this.conversationListActions(); }, this.showArchived ? this.tr('已归档') : this.tr('会话'), CHAT_TAB);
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
      if (title.length > 0 && this.compactTitle[index]) {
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

  private async loadAppVersion(): Promise<void> {
    try {
      const bundle = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.appVersion = bundle.versionName;
    } catch (error) {
      hilog.warn(0xD002, 'WhatsAqq', 'Unable to read the app version: %{public}d', (error as BusinessError).code);
    }
  }

  @Builder
  private menuRow(icon: Resource, title: string, action: () => void, detail: string = '') {
    Row({ space: 12 }) {
      SymbolGlyph(icon).fontSize(21).fontColor([INK]);
      Text(title).fontSize(16).fontColor(INK).layoutWeight(1);
      if (detail) {
        Text(detail).fontSize(14).fontColor(MUTED);
      }
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([MUTED]);
    }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 14, right: 14 }).onClick(action);
  }

  @Builder
  private callsPageActions() {
    Row() {
      this.iconButton(null, this.tr('通话菜单'), () => { this.panel = 'calls-menu'; });
      Blank();
    }.width('100%');
  }

  @Builder
  private callsPage() {
    Stack({ alignContent: Alignment.Top }) {
      List({ scroller: this.callsScroller }) {
        ListItem() {
          Column({ space: 12 }) {
            this.pageHeading(this.tr('通话'));
            Row({ space: 8 }) {
              this.chip(this.tr('全部'), !this.missedOnly && !this.favoriteCallsOnly, () => {
                this.missedOnly = false;
                this.favoriteCallsOnly = false;
              });
              this.chip(this.tr('未接'), this.missedOnly, () => {
                this.missedOnly = true;
                this.favoriteCallsOnly = false;
              });
              this.chip(this.tr('收藏'), this.favoriteCallsOnly, () => {
                this.missedOnly = false;
                this.favoriteCallsOnly = true;
                this.loadFavorites();
              });
            }.width('100%');
            this.sectionTitle(this.tr('最近通话'));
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
                Text(this.conversationTime(call.timestamp)).fontSize(12).fontColor(MUTED);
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
            Text(this.callsState === 'loading' ? this.tr('正在同步通话记录') : this.callsState === 'failed' ? this.tr('通话记录同步失败')
              : this.missedOnly ? this.tr('暂无未接记录') : this.favoriteCallsOnly ? this.tr('暂无收藏联系人的通话记录')
              : this.tr('当前关联未收到通话记录'))
              .fontSize(15).fontColor(MUTED).width('100%').textAlign(TextAlign.Center).padding(25);
          }
        }
      }.height('100%').width('100%').padding({ left: 8, right: 8 })
        .contentStartOffset(HOME_ACTION_HEIGHT + this.topInset())
        .onDidScroll(() => this.updateCompactTitle(CALL_TAB, this.callsScroller))
        .contentEndOffset(deviceInfo.sdkApiVersion >= IMMERSIVE_MATERIAL_API ? 80 + this.bottomInset() : 0)
        .divider({ strokeWidth: '1px', color: ROW_SEPARATOR, startMargin: 62, endMargin: 12 }).scrollBar(BarState.Off);
      this.homeActions(() => { this.callsPageActions(); }, this.tr('通话'), CALL_TAB);
    }.width('100%').height('100%').backgroundColor(WHITE);
  }

  @Builder
  private profileActions() {
    Row({ space: 8 }) {
      this.iconButton($r('sys.symbol.magnifyingglass'), this.tr('搜索设置'), () => {
        this.settingsQuery = '';
        this.panel = 'settings-search';
      });
      Blank();
      if (this.contactQrPhone().length > 0) {
        this.iconButton($r('sys.symbol.qrcode'), this.tr('联系二维码'), () => { this.panel = 'contact-qr'; });
      }
      this.iconButton($r('sys.symbol.square_and_pencil'), this.tr('编辑资料'), () => {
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
          Column({ space: 12 }) {
            this.avatar(this.accountName || 'WA', 84, this.accountPhone || this.accountLid);
            Text(this.accountName || this.tr('WhatsApp 账号')).fontSize(27).fontWeight(FontWeight.Bold).fontColor(INK)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.accountPhone.length > 0) {
              Text('+' + this.accountPhone.split('@')[0]).fontSize(14).fontColor(MUTED);
            }
          }.width('100%').padding({ top: 6, bottom: 12 });
          Column() {
            this.menuRow($r('sys.symbol.archivebox'), this.tr('分类列表'), () => this.startLists());
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.message'), this.tr('已归档会话'), () => {
              this.showArchived = true;
              this.resetChatSearch();
              this.tabController.changeIndex(CHAT_TAB);
            });
          }.width('100%').backgroundColor(WHITE).borderRadius(18);
          Column() {
            this.menuRow($r('sys.symbol.person'), this.tr('账号'), () => { this.panel = 'account'; });
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.link'), this.tr('设备关联'), () => { this.panel = 'devices'; });
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.bell'), this.tr('系统通知'), () => { void this.configureNotifications(); });
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.paintpalette'), this.tr('外观'), () => this.tapAppearance());
            Divider().color(LINE).margin({ left: 47 });
            this.menuRow($r('sys.symbol.translate'), this.tr('语言'), () => { this.feedback = ''; this.panel = 'language'; });
          }.width('100%').backgroundColor(WHITE).borderRadius(18);
          Column() {
            this.menuRow($r('sys.symbol.link'), this.tr('开源项目'), () => {
              void this.openMessageLink('https://github.com/crmne/zapfast');
            }, 'ZapFast');
            if (this.appVersion) {
              Divider().color(LINE).margin({ left: 47 });
              Row({ space: 12 }) {
                SymbolGlyph($r('sys.symbol.info_circle')).fontSize(21).fontColor([INK]);
                Text(this.tr('应用版本')).fontSize(16).fontColor(INK).layoutWeight(1);
                Text(this.appVersion).fontSize(14).fontColor(MUTED);
              }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 14, right: 14 });
            }
          }.width('100%').backgroundColor(WHITE).borderRadius(18);
        }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET, top: HOME_ACTION_HEIGHT + this.topInset() + 3, bottom: 95 + this.bottomInset() });
      }.width('100%').height('100%').scrollBar(BarState.Off);
      this.homeActions(() => { this.profileActions(); }, '', PROFILE_TAB);
    }.width('100%').height('100%').backgroundColor(PAPER);
  }

  @Builder
  private deviceSettings() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.tr('设备关联')).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK);
          Text(this.connectionLabel()).fontSize(14).fontColor(MUTED);
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      }.width('100%').padding(14).backgroundColor(WHITE)
        .borderRadius(16).border({ width: 1, color: LINE });
      if (this.canConnect()) {
        Button(this.tr('重新连接'), { type: ButtonType.Normal })
          .fontSize(15).fontColor(WHITE).backgroundColor(INK).borderRadius(12)
          .padding({ left: 16, right: 16 }).enabled(!this.starting)
          .onClick(() => { void this.connect(); });
      } else {
        Button(this.tr('断开当前连接'), { type: ButtonType.Normal })
          .fontSize(15).fontColor(INK).backgroundColor(AVATAR_BG).borderRadius(12)
          .padding({ left: 16, right: 16 })
          .enabled(this.status === 'online' && !this.sending)
          .onClick(() => {
            if (native.stop()) {
              this.refresh();
            }
          });
      }
      Text(this.tr('再次连接时会使用保存在本机的关联会话。'))
        .fontSize(14).fontColor(MUTED);
    }.alignItems(HorizontalAlign.Start).width('100%').padding(18);
  }

  @Builder
  private tabLabel(label: string, icon: Resource, index: number) {
    Column({ space: 2 }) {
      if (index === PROFILE_TAB) {
        this.avatar(this.accountName || 'WA', 23, this.accountPhone || this.accountLid);
      } else {
        SymbolGlyph(icon).fontSize(22)
          .fontColor([this.tab === index ? $r('sys.color.brand') : $r('sys.color.font_primary')]);
      }
      if (this.showTabText) {
        Text(label).fontSize(11).fontWeight(FontWeight.Medium).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.tab === index ? $r('sys.color.brand') : $r('sys.color.font_primary'));
      }
    }.width('100%').height('100%').justifyContent(FlexAlign.Center).accessibilityText(label);
  }

  @Builder
  private homeTabs() {
    Tabs({ barPosition: BarPosition.End, index: this.tab, controller: this.tabController }) {
      TabContent() { this.callsPage(); }
        .tabBar(this.tabLabel(this.tr('通话'), $r('sys.symbol.phone'), CALL_TAB))
        .onWillShow(() => this.loadActiveTab(false, CALL_TAB));
      TabContent() { this.conversationList(); }
        .tabBar(this.tabLabel(this.tr('会话'), $r('sys.symbol.message'), CHAT_TAB));
      TabContent() { this.profile(); }
        .tabBar(this.tabLabel(this.tr('我的'), $r('sys.symbol.person'), PROFILE_TAB));
    }.layoutWeight(1).width('100%').vertical(false).barHeight(this.tabHeight)
      .attributeModifier(new PhoneTabMaterial(this.bottomInset(), this.tabHeight, this.showTabText))
      .onChange((index: number) => {
        this.tab = index;
        this.loadActiveTab(false, index);
      });
  }

  @Builder
  private composeTitle() {
    Row({ space: 10 }) {
      this.iconButton($r('sys.symbol.xmark'), this.tr('关闭新对话'), () => this.closePanel());
      Text(this.composeMode === 'group' ? this.tr('新建群聊') : this.composeMode === 'contact' ? this.tr('新联系人') : this.tr('新对话'))
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1);
    }.width('100%').padding({ left: HOME_INSET, right: HOME_INSET });
  }

  @Builder
  private composeSearchBox() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([MUTED]);
      TextInput({ placeholder: this.tr('搜索姓名或号码'), text: this.composeSearch })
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
        if (this.photoIsVideo) {
          Text(this.tr('待发送视频')).fontSize(16).fontColor(INK);
        } else {
          Image(fileUri.getUriFromPath(this.photoPath)).width('100%').height(100).objectFit(ImageFit.Contain)
            .accessibilityText(this.tr('待发送照片'));
        }
        Text(this.photoIsVideo ? this.tr('选择视频接收人') : this.tr('选择照片接收人')).fontSize(14).fontColor(MUTED);
      }
      if (this.composeMode === 'directory') {
        this.composeSearchBox();
        if (this.composeSearch.trim().length === 0) {
          this.menuRow($r('sys.symbol.person_2'), this.tr('新建群聊'), () => { this.composeMode = 'group'; });
          this.menuRow($r('sys.symbol.person'), this.tr('新联系人'), () => { this.composeMode = 'contact'; });
          Divider().color(LINE);
        }
        if (/^[+0-9][+0-9 ()-]{6,20}$/.test(this.composeSearch.trim())) {
          this.menuRow($r('sys.symbol.message'), this.tr('向此号码发消息'), () => this.findContact(this.composeSearch));
        }
        this.sectionTitle(this.tr('联系人'));
        if (this.accountPhone.length > 0 && this.contactMatches(this.accountName + ' ' + this.tr('给自己发消息'), this.accountPhone)) {
          this.recipient(this.accountName ? this.tr('{0}（你）', this.accountName) : this.tr('给自己发消息'), this.accountPhone,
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
        this.sectionTitle(this.tr('会话'));
        ForEach(this.chats.filter((chat: ChatRow): boolean =>
          chat.id !== this.accountPhone && chat.id !== this.accountLid && this.contactMatches(chat.title, chat.id) &&
          !this.contacts.some((contact: DirectoryEntry): boolean => contact.id === chat.id)), (chat: ChatRow) => {
          this.recipient(chat.title, chat.id, () => {
            this.panel = '';
            this.openChat(chat);
          });
        }, (chat: ChatRow): string => chat.id);
      } else {
        this.chip(this.tr('返回联系人列表'), false, () => {
          this.composeMode = 'directory';
          this.composeState = 'idle';
        });
        TextInput({ placeholder: this.composeMode === 'group' ? this.tr('群聊名称') : this.tr('联系人姓名'), text: this.composeName })
          .height(43).maxLength(100).borderRadius(22).backgroundColor(PAPER)
          .onChange((value: string) => { this.composeName = value; });
        if (this.composeMode === 'group') {
          this.composeSearchBox();
          this.sectionTitle(this.tr('选择群成员'));
        } else {
          TextInput({ placeholder: this.tr('手机号码（含国际区号）'), text: this.composeNumber }).type(InputType.PhoneNumber)
            .height(43).borderRadius(22).backgroundColor(PAPER)
            .onChange((value: string) => { this.composeNumber = value; });
        }
        Button(this.composeMode === 'group' ? this.tr('创建群聊') : this.tr('保存联系人'), { type: ButtonType.Capsule })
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
        Text(this.composeState === 'loading' ? this.tr('正在处理') : this.composeState === 'invalid' ? this.tr('请输入含国际区号的手机号') :
          this.composeState === 'not_found' ? this.tr('这个号码未注册 WhatsApp') : this.tr('操作未确认，请检查连接或号码'))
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
            this.chip(this.tr('新分类'), false, () => this.startLists());
          }
        }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off);
      }
      TextInput({ placeholder: this.tr('分类名称'), text: this.listName }).maxLength(32)
        .backgroundColor(PAPER).borderRadius(22)
        .onChange((value: string) => { this.listName = value; });
      Button(this.tr('保存分类'), { type: ButtonType.Capsule }).height(41).backgroundColor(INK)
        .enabled(this.listName.trim().length > 0 && this.listMembers.length > 0)
        .onClick(() => this.saveChatList());
      if (this.lists.some((list: ChatList): boolean => list.name === this.listName)) {
        this.chip(this.tr('移除本机分类'), false, () => {
          if (native.shellAction('list-remove', this.listName)) {
            this.startLists();
            this.pickCategory(0);
          }
        });
      }
      this.sectionTitle(this.tr('选择会话'));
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
      case 'compose': return this.tr('新对话');
      case 'lists': return this.tr('分类列表');
      case 'devices': return this.tr('设备关联');
      case 'account': return this.tr('账号');
      case 'appearance': return this.tr('外观');
      case 'language': return this.tr('语言');
      case 'settings-search': return this.tr('搜索设置');
      case 'contact-qr': return this.tr('联系二维码');
      case 'profile-edit': return this.tr('编辑资料');
      case 'camera': return this.tr('相机');
      case 'call': return this.tr('通话信息');
      case 'chat-menu': return this.tr('会话菜单');
      case 'calls-menu': return this.tr('通话菜单');
      default: return this.tr('设置');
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
          .border({ width: 1, color: LINE }).accessibilityText(this.tr('背景颜色：{0}', color))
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
      this.sectionTitle(this.tr('主题模式'));
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        this.chip(this.tr('跟随系统'), this.appearanceTheme === 'system', () => { this.appearanceTheme = 'system'; void this.saveAppearance(); });
        this.chip(this.tr('浅色'), this.appearanceTheme === 'light', () => { this.appearanceTheme = 'light'; void this.saveAppearance(); });
        this.chip(this.tr('深色'), this.appearanceTheme === 'dark', () => { this.appearanceTheme = 'dark'; void this.saveAppearance(); });
        this.chip('Messages', this.appearanceTheme === 'messages', () => { this.appearanceTheme = 'messages'; void this.saveAppearance(); });
      }.width('100%');
      this.sectionTitle(this.tr('标签栏'));
      Text(this.tr('标签栏高度')).fontSize(15).fontColor(INK);
      Row({ space: 10 }) {
        ForEach(TAB_HEIGHTS, (height: number) => {
          this.chip(height.toString() + ' vp', this.tabHeight === height, () => {
            this.tabHeight = height;
            void this.saveAppearance();
          });
        }, (height: number): string => height.toString());
      }.width('100%');
      Row() {
        Text(this.tr('显示标签文字')).fontSize(16).fontColor(INK).layoutWeight(1);
        Toggle({ type: ToggleType.Switch, isOn: this.showTabText }).attributeModifier(this.switchMaterial)
          .accessibilityText(this.tr('显示标签文字')).onChange((value: boolean) => {
            this.showTabText = value;
            void this.saveAppearance();
          });
      }.width('100%');
      this.sectionTitle(this.tr('聊天背景'));
      Row({ space: 10 }) {
        this.chip(this.tr('主题默认'), this.lightWallpaperColor.length === 0 && this.darkWallpaperColor.length === 0 && this.wallpaperPicture.length === 0, () => {
          this.lightWallpaperColor = '';
          this.darkWallpaperColor = '';
          this.wallpaperPicture = '';
          void this.saveAppearance();
        });
        this.chip(this.tr('选照片'), this.wallpaperPicture.length > 0, () => { void this.selectWallpaper(); });
      }.width('100%');
      Row() {
        Text(this.tr('图案底纹')).fontSize(16).fontColor(INK).layoutWeight(1);
        Toggle({ type: ToggleType.Switch, isOn: this.wallpaperDoodles }).attributeModifier(this.switchMaterial)
          .onChange((value: boolean) => {
          this.wallpaperDoodles = value;
          void this.saveAppearance();
        });
      }.width('100%');
      this.wallpaperPalette(LIGHT_WALLPAPERS, this.tr('浅色背景'), false);
      this.wallpaperPalette(DARK_WALLPAPERS, this.tr('深色背景'), true);
      if (this.feedback.length > 0) {
        Text(this.feedback).fontSize(14).fontColor(MUTED);
      }
    }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
  }

  @Builder
  private languagePage() {
    Column() {
      ForEach(APP_LANGUAGES, (item: AppLanguage) => {
        Row({ space: 12 }) {
          Text(item.tag === 'system' ? this.tr('跟随系统') : item.name)
            .fontSize(16).fontColor(INK).layoutWeight(1);
          if (this.appLanguage === item.tag) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(19).fontColor([$r('sys.color.brand')]);
          }
        }.width('100%').padding({ left: 15, right: 15 }).constraintSize({ minHeight: 48 })
          .onClick(() => { void this.applyLanguage(item.tag, true); });
        Divider().strokeWidth('1px').color(ROW_SEPARATOR);
      }, (item: AppLanguage): string => item.tag);
      if (this.feedback.length > 0) {
        Text(this.feedback).fontSize(14).fontColor(MUTED).padding(12);
      }
    }.width('100%').padding(14);
  }

  @Builder
  private shellPanelActions() {
    Row({ space: 11 }) {
      this.iconButton($r('sys.symbol.chevron_left'), this.tr('返回'), () => this.closePanel());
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
        } else if (this.panel === 'devices') {
          this.deviceSettings();
        } else if (this.panel === 'language') {
          this.languagePage();
        } else if (this.panel === 'chat-menu') {
          Column() {
            this.menuRow($r('sys.symbol.archivebox'), this.tr('已归档会话'), () => {
              this.panel = '';
              this.showArchived = true;
              this.resetChatSearch();
            });
            this.menuRow($r('sys.symbol.plus'), this.tr('管理分类'), () => this.startLists());
            this.menuRow($r('sys.symbol.paintpalette'), this.tr('外观'), () => this.tapAppearance());
          }.width('100%').padding(17);
        } else if (this.panel === 'calls-menu') {
          Column({ space: 12 }) {
            this.chip(this.tr('同步通话记录'), false, () => { this.loadActiveTab(true, CALL_TAB); this.panel = ''; });
            Text(this.tr('拨号、预约和实时通话暂未接通。')).fontSize(14).fontColor(MUTED);
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start);
        } else if (this.panel === 'settings-search') {
          Column({ space: 10 }) {
            TextInput({ placeholder: this.tr('搜索设置'), text: this.settingsQuery }).height(43)
              .backgroundColor(PAPER).borderRadius(22).onChange((value: string) => { this.settingsQuery = value; });
            if (this.tr('分类列表').toLowerCase().includes(this.settingsQuery.trim().toLowerCase())) {
              this.menuRow($r('sys.symbol.archivebox'), this.tr('分类列表'), () => this.startLists());
            }
            if (this.tr('设备关联').toLowerCase().includes(this.settingsQuery.trim().toLowerCase())) {
              this.menuRow($r('sys.symbol.link'), this.tr('设备关联'), () => { this.panel = 'devices'; });
            }
            if (this.tr('账号').toLowerCase().includes(this.settingsQuery.trim().toLowerCase())) {
              this.menuRow($r('sys.symbol.person'), this.tr('账号'), () => { this.panel = 'account'; });
            }
            if (this.tr('外观').toLowerCase().includes(this.settingsQuery.trim().toLowerCase())) {
              this.menuRow($r('sys.symbol.paintpalette'), this.tr('外观'), () => this.tapAppearance());
            }
            if (this.tr('语言').toLowerCase().includes(this.settingsQuery.trim().toLowerCase())) {
              this.menuRow($r('sys.symbol.translate'), this.tr('语言'), () => { this.feedback = ''; this.panel = 'language'; });
            }
          }.width('100%').padding(17);
        } else if (this.panel === 'contact-qr') {
          this.contactQrCard();
        } else if (this.panel === 'profile-edit') {
          Column({ space: 14 }) {
            TextInput({ placeholder: this.tr('显示姓名'), text: this.profileName }).maxLength(25).height(43)
              .backgroundColor(PAPER).borderRadius(22).onChange((value: string) => { this.profileName = value; });
            Button(this.profileSaveState === 'loading' ? this.tr('正在保存') : this.tr('保存姓名'), { type: ButtonType.Capsule })
              .height(43).width('100%').backgroundColor(INK)
              .enabled(this.status === 'online' && this.profileName.trim().length > 0 &&
                this.profileName.trim() !== this.accountName && this.profileSaveState !== 'loading')
              .onClick(() => {
                if (native.shellAction('profile-name', this.profileName.trim())) {
                  this.profileSaveState = 'loading';
                }
              });
            if (this.profileSaveState === 'failed' || this.profileSaveState === 'pending') {
              Text(this.profileSaveState === 'pending' ? this.tr('已保存，等待其他设备同步') : this.tr('未能保存，请重试'))
                .fontSize(14).fontColor(MUTED);
            }
          }.width('100%').padding(17);
        } else if (this.panel === 'appearance') {
          this.appearancePage();
        } else if (this.panel === 'account') {
          Column({ space: 12 }) {
            this.avatar(this.accountName || 'WA', 76, this.accountPhone || this.accountLid);
            Text(this.accountName || this.tr('WhatsApp 账号')).fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
            if (this.accountPhone.length > 0) {
              Text('+' + this.accountPhone.split('@')[0]).fontSize(15).fontColor(MUTED);
            }
          }.width('100%').padding(24);
        } else if (this.panel === 'call' && this.selectedCall !== null) {
          Column({ space: 10 }) {
            this.avatar(this.callTitle(this.selectedCall.chat), 68, this.selectedCall.chat);
            Text(this.callTitle(this.selectedCall.chat)).fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
            Text(this.callKind(this.selectedCall)).fontSize(15).fontColor(MUTED);
            Text(this.displayDay(this.selectedCall.timestamp) + ' ' + messageClock(this.selectedCall.timestamp, this.appLocale))
              .fontSize(15).fontColor(MUTED);
            if (this.selectedCall.duration > 0) {
              Text(this.tr('时长：{0} 秒', this.selectedCall.duration.toString())).fontSize(15).fontColor(MUTED);
            }
          }.width('100%').padding(24);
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
      this.getUIContext().getPromptAction().showToast({ message: this.tr('消息操作需要 WhatsApp 连接。') });
    }
  }

  private async copyMessage(message: ChatMessage): Promise<void> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, message.text));
      this.feedback = this.tr('已复制');
    } catch (_) {
      this.feedback = this.tr('无法复制消息');
    }
  }

  private canForward(message: ChatMessage): boolean {
    return !/^\[(图片|视频|语音|文件|贴纸|联系人|通话|位置|投票|活动)\]/.test(message.text);
  }

  private beginInlineEdit(message: ChatMessage): void {
    if (this.selected !== message.chat || !this.canEdit(message) || this.sending ||
      this.preparingPhoto || this.messageActionState === 'loading') {
      return;
    }
    if (this.editingMessage === null) {
      this.draftBeforeEdit = this.draft;
    }
    this.editingMessage = message;
    this.draft = message.text;
    this.messageActionState = 'idle';
    this.composerTray = '';
    this.feedback = '';
    setTimeout(() => {
      if (this.editingMessage?.id === message.id && this.selected === message.chat) {
        this.getUIContext().getFocusController().requestFocus('chat-composer-input');
        this.composerController.caretPosition(message.text.length);
      }
    }, 150);
  }

  private finishInlineEdit(): void {
    if (this.editingMessage !== null) {
      this.editingMessage = null;
      this.draft = this.draftBeforeEdit;
      this.draftBeforeEdit = '';
      this.composerTray = '';
    }
  }

  private canEdit(message: ChatMessage): boolean {
    return message.outgoing && message.timestamp > 0 && Date.now() / 1000 - message.timestamp <= 15 * 60 &&
      this.canForward(message);
  }

  private dismissBubbleMenu(): void {
    if (this.videoMenuKey) {
      this.videoMenuKey = '';
    } else {
      this.getUIContext().getContextMenuController().close();
    }
  }

  private chooseReaction(message: ChatMessage, emoji: string): void {
    if (this.panel === 'reaction-picker') {
      this.closePanel();
    } else {
      this.dismissBubbleMenu();
    }
    this.requestMessageAction('message-react', message, message.reaction === emoji ? '' : emoji);
  }

  private showReactionPicker(message: ChatMessage): void {
    this.dismissBubbleMenu();
    setTimeout(() => {
      if (!this.panel && this.selected === message.chat) {
        this.openMessageAction('reaction-picker', message);
      }
    }, 320);
  }

  @Builder
  private reactionBar(message: ChatMessage) {
    Row({ space: 2 }) {
      ForEach(QUICK_REACTIONS, (emoji: string) => {
        Button({ type: ButtonType.Circle }) {
          Text(emoji).width('100%').fontSize(21).textAlign(TextAlign.Center);
        }.width(31).height(39).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText(emoji)
          .onClick(() => this.chooseReaction(message, emoji));
      }, (emoji: string): string => emoji);
      Button('+', { type: ButtonType.Circle }).width(32).height(32).fontSize(20).padding(0)
        .backgroundColor(PAPER).fontColor(INK).accessibilityText(this.tr('更多回应'))
        .onClick(() => this.showReactionPicker(message));
    }.justifyContent(FlexAlign.Center).padding({ top: 4, bottom: 4 });
  }

  @Builder
  private bubbleMenu(message: ChatMessage) {
    Menu() {
      MenuItem(() => { this.reactionBar(message); });
      MenuItem({ content: this.tr('回复'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrowshape_turn_up_left')) })
        .onClick(() => this.startReply(message));
      if (this.canForward(message)) {
        MenuItem({ content: this.tr('转发'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrowshape_turn_up_right')) })
          .onClick(() => this.openMessageAction('message-forward', message));
      }
      if (message.imagePath || message.videoPath) {
        MenuItem({ content: this.tr('保存到相册'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrow_down_to_line')) })
          .onClick(() => { void this.saveToGallery(message.imagePath || message.videoPath, Boolean(message.videoPath)); });
      }
      if (!/^\[(图片|视频)\]$/.test(message.text)) {
        MenuItem({ content: this.tr('拷贝'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.doc')) })
          .onClick(() => { void this.copyMessage(message); });
      }
      if (this.canEdit(message)) {
        MenuItem({ content: this.tr('编辑'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.square_and_pencil')) })
          .onClick(() => this.beginInlineEdit(message));
      }
      MenuItem({ content: this.tr('删除'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')) })
        .contentFontColor('#DF4B55').onClick(() => {
          this.dismissBubbleMenu();
          this.requestMessageAction('message-delete', message);
        });
      MenuItem({ content: this.tr('更多'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.ellipsis_circle')) })
        .onClick(() => { this.receiptInfo = message; });
    }
  }

  @Builder
  private messageActionSheet() {
    Column({ space: 12 }) {
      if (this.messageActionTarget !== null) {
        Text(this.panel === 'message-forward' ? this.tr('转发消息') : this.tr('选择回应'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK);
        if (this.panel === 'message-forward') {
          TextInput({ placeholder: this.tr('搜索接收会话'), text: this.forwardingSearch }).height(42).borderRadius(21)
            .backgroundColor(PAPER).onChange((value: string) => { this.forwardingSearch = value; });
          Scroll() {
            Column() {
              ForEach(this.chats.filter((chat: ChatRow): boolean =>
                chat.title.toLowerCase().includes(this.forwardingSearch.trim().toLowerCase())), (chat: ChatRow) => {
                this.recipient(chat.title, chat.id, () => { this.forwardingTo = chat; }, this.forwardingTo?.id === chat.id);
              }, (chat: ChatRow): string => chat.id);
            }.width('100%');
          }.width('100%').layoutWeight(1).scrollBar(BarState.Auto);
          Button(this.forwardingTo === null ? this.tr('选择接收会话') : this.tr('转发给 {0}', this.forwardingTo.title), { type: ButtonType.Capsule })
            .height(42).backgroundColor(INK).fontColor(WHITE)
            .enabled(this.forwardingTo !== null && this.messageActionState !== 'loading' && this.status === 'online')
            .onClick(() => {
              if (this.messageActionTarget !== null && this.forwardingTo !== null) {
                this.requestMessageAction('message-forward', this.messageActionTarget, this.forwardingTo.id);
              }
            });
        } else {
          this.emojiPicker((emoji: string) => {
            if (this.messageActionTarget !== null) {
              this.chooseReaction(this.messageActionTarget, emoji);
            }
          });
        }
        if (this.messageActionState === 'loading' || this.messageActionState === 'failed') {
          Text(this.messageActionState === 'loading' ? this.tr('正在处理') : this.tr('操作未确认，请稍后重试'))
            .fontSize(14).fontColor(MUTED);
        }
        Button(this.tr('取消'), { type: ButtonType.Capsule }).height(38).fontColor(INK).backgroundColor(PAPER)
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
        this.attachmentIcon($r('sys.symbol.picture_on_square'), this.tr('照片'), '#2786D4', () => {
          this.composerTray = ''; void this.choosePhoto();
        });
        this.attachmentIcon($r('sys.symbol.video'), this.tr('视频'), '#2786D4', () => {
          this.composerTray = ''; void this.choosePhoto(true);
        });
        this.attachmentIcon($r('sys.symbol.camera'), this.tr('相机'), '#637986', () => {
          this.composerTray = ''; void this.takePhoto();
        });
        this.attachmentIcon($r('sys.symbol.mappin_and_rectangle'), this.tr('位置'), '#00896F', () => this.openAttachment('location'));
      }.width('100%');
      Row() {
        this.attachmentIcon($r('sys.symbol.person'), this.tr('联系人'), '#687D87', () => this.openAttachment('contact'));
        this.attachmentIcon($r('sys.symbol.doc'), this.tr('文档'), '#008BB6', () => { void this.chooseDocument(); });
        this.attachmentIcon($r('sys.symbol.list_bullet'), this.tr('投票'), '#A96B08', () => this.openAttachment('poll'));
        Blank().layoutWeight(1);
      }.width('100%');
    }.width('100%').padding({ top: 8, bottom: 4 }).borderRadius(20)
      .backgroundColor($r('app.color.zap_composer'));
  }

  @Builder
  private attachmentEditor() {
    Column({ space: 9 }) {
      Row({ space: 8 }) {
        Text(this.composerTray === 'location' ? this.tr('发送位置') : this.composerTray === 'contact' ? this.tr('分享联系人') :
          this.composerTray === 'poll' ? this.tr('创建投票') : this.tr('发送文档'))
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(BUBBLE_TEXT).layoutWeight(1);
        Button(this.tr('关闭')).fontSize(12).fontColor(BUBBLE_META).backgroundColor(Color.Transparent)
          .onClick(() => { this.composerTray = ''; });
      }.width('100%');
      if (this.composerTray === 'document') {
        Text(this.documentName || this.tr('尚未选择文档')).fontColor(BUBBLE_TEXT).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Row({ space: 8 }) {
          this.chip(this.tr('选择文件'), false, () => { void this.chooseDocument(); });
          if (this.documentUri.length > 0) {
            this.chip(this.tr('发送文档'), true, () => { void this.sendDocument(); });
          }
        }.width('100%');
      } else if (this.composerTray === 'contact') {
        TextInput({ placeholder: this.tr('搜索联系人'), text: this.attachmentText }).height(38)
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
          this.chip(this.tr('发送所选联系人'), true, () => this.sendStructuredAttachment());
        }
      } else {
        if (this.composerTray === 'location') {
          if (this.locating) {
            Text(this.tr('正在获取当前位置…')).fontSize(13).fontColor(BUBBLE_META);
          } else if (this.locationError) {
            Row({ space: 8 }) {
              Text(this.locationError).fontSize(13).fontColor(BUBBLE_META).layoutWeight(1);
              this.chip(this.tr('重试'), false, () => { void this.locateAttachment(); });
            }.width('100%');
          }
        }
        TextInput({
          placeholder: this.composerTray === 'location' ? this.tr('纬度') : this.tr('投票问题'),
          text: this.attachmentText
        }).height(39).maxLength(120).enabled(this.composerTray !== 'location' || !this.locating)
          .onChange((value: string) => { this.attachmentText = value; });
        if (this.composerTray === 'poll') {
          TextArea({ placeholder: this.tr('每行填写一个投票选项'), text: this.attachmentDetail }).height(84).maxLength(2048)
            .onChange((value: string) => { this.attachmentDetail = value; });
          Row() {
            Text(this.tr('允许多选')).fontSize(13).fontColor(BUBBLE_TEXT).layoutWeight(1);
            Toggle({ type: ToggleType.Switch, isOn: this.pollMultiple }).attributeModifier(this.switchMaterial)
              .onChange((value: boolean) => { this.pollMultiple = value; });
          }.width('100%');
        } else {
          TextInput({ placeholder: this.composerTray === 'location' ? this.tr('经度') : 'YYYY-MM-DD HH:mm',
            text: this.attachmentDetail }).height(39).maxLength(32)
            .enabled(this.composerTray !== 'location' || !this.locating)
            .onChange((value: string) => { this.attachmentDetail = value; });
        }
        Button(this.sending ? this.tr('发送中') : this.tr('发送'), { type: ButtonType.Capsule }).height(38)
          .backgroundColor('#008069').fontColor('#FFFFFF').enabled(this.status === 'online' && !this.sending &&
            (this.composerTray !== 'location' || (!this.locating &&
              this.attachmentText.trim().length > 0 && this.attachmentDetail.trim().length > 0)))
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
    const available = Math.max(95, this.composerWidth > 0 ? this.composerWidth - 24 : this.conversationWidth - 172);
    const lines = this.draft.split('\n').reduce((count: number, line: string): number => count +
      Math.max(1, Math.ceil(context.px2vp(context.getMeasureUtils().measureText({
        textContent: line, fontSize: 16
      })) / available)), 0);
    return 44 + 22 * (Math.min(5, lines) - 1);
  }

  private toggleTray(tray: string): void {
    this.getUIContext().getFocusController().clearFocus();
    this.composerTray = this.composerTray === tray ? '' : tray;
  }

  @Builder
  private composerInput() {
    Row({ space: 6 }) {
      if (this.editingMessage === null) {
        this.iconButton($r('sys.symbol.plus'), this.tr('附件'), () => this.toggleTray('attachment'));
      }
      this.iconButton($r('sys.symbol.face_smiling'), this.tr('表情'), () => this.toggleTray('emoji'));
      Stack({ alignContent: Alignment.Start }) {
        Button({ type: ButtonType.Capsule }) {
          Row();
        }.width('100%').height('100%').borderRadius(22).clip(true)
          .attributeModifier(this.headerMaterial)
          .backgroundBlurStyle(GLASS_AVAILABLE ? BlurStyle.NONE : BlurStyle.COMPONENT_ULTRA_THIN)
          .accessibilityLevel('no').hitTestBehavior(HitTestMode.None);
        TextArea({ placeholder: this.tr('输入消息'), text: this.draft, controller: this.composerController })
          .id('chat-composer-input')
          .width('100%').height('100%').padding({ left: 12, right: 12, top: 11, bottom: 11 })
          .lineHeight(22).maxLength(4000).fontSize(16).fontColor(BUBBLE_TEXT).placeholderColor(Color.Transparent)
          .backgroundColor(Color.Transparent)
          .onFocus(() => { this.composerTray = ''; })
          .onChange((value: string) => { this.draft = value; });
        if (this.draft.length === 0) {
          Text(this.tr('输入消息')).fontSize(16).lineHeight(22).fontColor(BUBBLE_META).margin({ left: 12, right: 12 })
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).accessibilityLevel('no').hitTestBehavior(HitTestMode.None);
        }
      }.layoutWeight(1).height('100%')
        .onAreaChange((_before: Area, area: Area) => {
          const width = Number(area.width);
          if (Math.abs(width - this.composerWidth) > 1) {
            this.composerWidth = width;
          }
        });
      if (this.editingMessage === null && this.draft.trim().length === 0 && !(this.photoPath.length > 0 && this.photoChat === this.selected)) {
        this.iconButton($r('sys.symbol.camera'), this.tr('拍照'), () => {
          this.composerTray = '';
          void this.takePhoto();
        });
      } else {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.editingMessage === null ? $r('sys.symbol.paperplane') : $r('sys.symbol.checkmark'))
            .fontSize(20).fontColor([$r('sys.color.brand')]);
        }.width(40).height(40).borderRadius(20).clip(true)
          .attributeModifier(this.headerMaterial)
          .accessibilityText(this.editingMessage !== null ? this.tr('保存编辑') : this.sending ? this.tr('发送中') : this.tr('发送'))
          .enabled(this.status === 'online' && !this.sending && !this.preparingPhoto &&
            (this.editingMessage === null || (this.messageActionState !== 'loading' &&
              this.draft.trim().length > 0 && this.draft !== this.editingMessage.text)))
          .onClick(() => { void this.send(); });
      }
    }.width('100%').height(this.composerHeight()).alignItems(VerticalAlign.Bottom);
  }

  @Builder
  private emojiPicker(onChoose: (emoji: string) => void) {
    Grid() {
      ForEach(EMOJI_CHOICES, (emoji: string) => {
        GridItem() {
          Stack() {
            Text(emoji).width('100%').textAlign(TextAlign.Center).fontSize(23).clip(false);
          }.width('100%').height(41).clip(false).onClick(() => onChoose(emoji));
        }
      }, (emoji: string): string => emoji);
    }.width('100%').height(178).columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
      .rowsGap(2).padding({ left: 6, right: 6, top: 6, bottom: 6 }).borderRadius(19)
      .backgroundColor($r('app.color.zap_composer')).scrollBar(BarState.Auto);
  }

  @Builder
  private messageComposer() {
    Column({ space: 6 }) {
      if (this.editingMessage !== null) {
        Row({ space: 8 }) {
          Text(this.messageActionState === 'loading' ? this.tr('正在保存编辑') : this.tr('编辑消息'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1);
          Button(this.tr('取消'), { type: ButtonType.Capsule }).fontSize(12).fontColor(INK)
            .backgroundColor(Color.Transparent).enabled(this.messageActionState !== 'loading')
            .onClick(() => this.finishInlineEdit());
        }.width('100%').padding({ left: 12, right: 5 }).borderRadius(16)
          .backgroundColor($r('app.color.zap_composer'));
      } else if (this.replyTo !== null) {
        Row({ space: 9 }) {
          Column({ space: 3 }) {
            Text(this.replyTo.outgoing ? this.tr('你') : this.replyTo.sender || this.title)
              .fontSize(12).fontWeight(FontWeight.Bold).fontColor($r('app.color.zap_quote_accent'));
            Text(this.localizeMediaPreview(this.replyTo.text)).fontSize(13).fontColor(BUBBLE_META).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
          Button(this.tr('取消')).fontSize(12).fontColor(BUBBLE_META).backgroundColor(Color.Transparent)
            .onClick(() => this.cancelReply());
        }.width('100%').padding({ left: 11, right: 5, top: 5, bottom: 5 })
          .borderRadius(9).borderWidth({ left: 3 }).borderColor($r('app.color.zap_quote_accent'))
          .backgroundColor($r('app.color.zap_quote'));
      }
      if (this.editingMessage === null && this.photoPath.length > 0 && this.photoChat === this.selected) {
        Row({ space: 12 }) {
          if (this.photoIsVideo) {
            SymbolGlyph($r('sys.symbol.video')).fontSize(27).fontColor([INK]).width(54).height(54);
          } else {
            Image(fileUri.getUriFromPath(this.photoPath)).width(54).height(54)
              .objectFit(ImageFit.Cover).borderRadius(8).accessibilityText(this.tr('待发送照片'));
          }
          Text(this.photoIsVideo ? this.tr('待发送视频') : this.tr('待发送照片')).fontSize(14).fontColor(BUBBLE_TEXT).layoutWeight(1);
          Button(this.tr('移除')).enabled(!this.sending && !this.preparingPhoto).onClick(() => this.clearPhoto());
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
      if (['location', 'contact', 'document', 'poll'].includes(this.composerTray)) {
        this.attachmentEditor();
      }
    }.width('100%').padding({ left: 9, right: 9, top: 5, bottom: this.keyboardHeight > 0 ? 4 : 7 });
  }

  private requestImage(message: ChatMessage, manual: boolean): void {
    if (message.chat !== this.selected || this.status !== 'online') {
      if (manual) {
        this.feedback = this.tr('连接后可以取回图片。');
      }
      return;
    }
    const key = this.thumbnailKey(message);
    const now = Date.now();
    if (!manual && now - (this.requestedImages.get(key) ?? 0) < 15000) {
      return;
    }
    if (native.shellAction(message.hasImage ? 'fetch-image' : 'image-history', JSON.stringify({
      chat: message.chat, id: message.id, author: message.author, outgoing: message.outgoing
    }))) {
      this.requestedImages.set(key, now);
    }
  }

  @Builder
  private photoBubble(message: ChatMessage) {
    Column({ space: 5 }) {
      if (message.imagePath) {
        Image(fileUri.getUriFromPath(message.imagePath)).width(174).height(122)
          .objectFit(ImageFit.Contain)
          .borderRadius(9).accessibilityText(this.tr('聊天图片，点击查看'))
          .onClick(() => this.openImage(message))
          .bindContextMenu(this.bubbleMenu(message), ResponseType.LongPress, {
            systemMaterial: this.menuMaterial, preview: MenuPreviewMode.IMAGE
          });
      } else {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.picture_on_square')).fontSize(20).fontColor([BUBBLE_META]);
          Text(message.hasImage ? this.tr('加载图片') : this.tr('从 iPhone 取回图片')).fontSize(14).fontColor(BUBBLE_TEXT);
        }.width('100%').height(68).justifyContent(FlexAlign.Center)
          .onClick(() => this.requestImage(message, true))
          .bindContextMenu(this.bubbleMenu(message), ResponseType.LongPress, {
            systemMaterial: this.menuMaterial
          })
          .onVisibleAreaChange([0, 0.5], (visible: boolean, ratio: number) => {
            if (visible && ratio >= 0.5 && message.hasImage) {
              this.requestImage(message, false);
            }
          });
      }
      if (message.text !== '[图片]') {
        this.linkedMessageText(message.text.replace(/^\[图片\] ?/, ''), BUBBLE_TEXT);
        this.messageYoutubePreviews(message.text);
      }
      Row() { this.bubbleMetadata(message); }.alignSelf(ItemAlign.End);
    }.width(174).constraintSize({ maxWidth: '100%' })
      .alignItems(message.outgoing ? HorizontalAlign.End : HorizontalAlign.Start);
  }

  private thumbnailKey(message: ChatMessage): string {
    return JSON.stringify([message.chat, message.id, message.outgoing, message.author]);
  }

  private isImage(message: ChatMessage): boolean {
    return message.hasImage || message.text.startsWith('[图片]');
  }

  private isVideo(message: ChatMessage): boolean {
    return message.hasVideo || message.text.startsWith('[视频]');
  }

  private durationLabel(seconds: number): string {
    const elapsed = Math.max(0, Math.floor(seconds));
    const time = Math.floor(elapsed / 60).toString() + ':' + (elapsed % 60).toString().padStart(2, '0');
    return time;
  }

  private requestVideo(message: ChatMessage, poster: boolean = false): void {
    if (message.chat !== this.selected) {
      return;
    }
    const key = this.thumbnailKey(message);
    const now = Date.now();
    if (poster && now - (this.requestedImages.get(key) ?? 0) < 15000) {
      return;
    }
    const kind = poster ? 'video-poster' : message.hasVideo ? 'fetch-video' : 'image-history';
    if (native.shellAction(kind, JSON.stringify({
      chat: message.chat, id: message.id, author: message.author, outgoing: message.outgoing
    }))) {
      if (poster) {
        this.requestedImages.set(key, now);
      } else {
        this.videoState = message.hasVideo ? 'loading' : 'history';
      }
    } else if (!poster) {
      this.videoState = 'failed';
    }
  }

  private openVideo(message: ChatMessage): void {
    this.imageFeedback = '';
    this.viewingVideo = message;
    this.videoState = 'idle';
    this.videoDuration = message.videoSeconds;
    this.videoPosition = 0;
    this.videoPrepared = false;
    this.videoPlaying = false;
    this.videoScrubbing = false;
    if (!message.videoPath) {
      if (this.status === 'online') {
        this.requestVideo(message);
      } else {
        this.videoState = 'failed';
      }
    }
  }

  private closeVideo(): void {
    if (this.viewingVideo?.videoPath && this.videoState !== 'failed') {
      this.videoController.stop();
    }
    this.viewingVideo = null;
    this.videoState = 'idle';
    this.videoPlaying = false;
  }

  private updateVideo(snapshot: Snapshot): void {
    const previous = this.viewingVideo;
    if (previous === null) {
      return;
    }
    const current = snapshot.messages.find((message: ChatMessage): boolean => message.id === previous.id &&
      message.outgoing === previous.outgoing && message.author === previous.author);
    if (current === undefined) {
      return;
    }
    const load = snapshot.videoLoad;
    if (previous.videoPath !== current.videoPath || previous.hasVideo !== current.hasVideo ||
      previous.videoPoster !== current.videoPoster) {
      this.viewingVideo = current;
    }
    if (current.videoPath) {
      return;
    }
    if (!previous.hasVideo && current.hasVideo) {
      this.requestVideo(current);
    } else if (load !== null && load.chat === current.chat && load.id === current.id) {
      this.videoState = load.state;
    } else if (this.videoState === 'history' &&
      ['timeout', 'failed', 'empty', 'unavailable', 'received', 'offline'].includes(snapshot.historyStatus)) {
      this.videoState = 'failed';
    }
  }

  private retryVideo(video: ChatMessage): void {
    if (video.videoPath) {
      this.videoPosition = 0;
      this.videoPrepared = false;
      this.videoState = 'idle';
    } else if (this.status === 'online') {
      this.requestVideo(video);
    }
  }

  @Builder
  private videoBubble(message: ChatMessage) {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (message.videoPoster) {
          Image(fileUri.getUriFromPath(message.videoPoster))
            .width('100%').height('100%').objectFit(ImageFit.Cover);
        }
        Circle({ width: 38, height: 38 }).fill('#78000000');
        SymbolGlyph($r('sys.symbol.play_fill')).fontSize(19).fontColor([Color.White]);
        if (message.videoSeconds > 0) {
          Text(this.durationLabel(message.videoSeconds)).fontSize(11).fontColor(Color.White)
            .padding({ left: 5, right: 5, top: 2, bottom: 2 }).backgroundColor('#79000000').borderRadius(5)
            .align(Alignment.BottomEnd).margin(6);
        }
      }.width(174).height(122).borderRadius(9).clip(true).backgroundColor('#5037494F')
        .accessibilityText(this.tr('播放视频'))
        .onClick(() => {
          if (!this.videoMenuKey) {
            this.openVideo(message);
          }
        })
        .gesture(LongPressGesture({ fingers: 1, duration: 450 }).onAction(() => {
          this.videoMenuKey = this.thumbnailKey(message);
        }))
        .bindContextMenu(this.videoMenuKey === this.thumbnailKey(message), this.bubbleMenu(message), {
          placement: message.outgoing ? Placement.BottomRight : Placement.BottomLeft,
          systemMaterial: this.menuMaterial,
          preview: MenuPreviewMode.IMAGE,
          onDisappear: () => {
            if (this.videoMenuKey === this.thumbnailKey(message)) {
              this.videoMenuKey = '';
            }
          }
        })
        .onVisibleAreaChange([0, 0.5], (visible: boolean, ratio: number) => {
          if (visible && ratio >= 0.5 && message.hasVideo && !message.videoPoster) {
            this.requestVideo(message, true);
          }
        });
      if (message.text !== '[视频]') {
        this.linkedMessageText(message.text.replace(/^\[视频\] ?/, ''), BUBBLE_TEXT);
        this.messageYoutubePreviews(message.text);
      }
      Row() { this.bubbleMetadata(message); }.alignSelf(ItemAlign.End);
    }.width(174).constraintSize({ maxWidth: '100%' })
      .alignItems(message.outgoing ? HorizontalAlign.End : HorizontalAlign.Start);
  }

  private openImage(message: ChatMessage): void {
    this.imageZoom = 1;
    this.imageX = 0;
    this.imageY = 0;
    this.imageFeedback = '';
    this.imageGlassTint = '#80A0A9AF';
    this.imageGlassSample = null;
    this.imageTapBlocked = false;
    this.imageTouches.clear();
    this.viewingMessage = message;
    this.viewingImage = message.imagePath;
    void sampleImageGlass(message.imagePath).then((sample: ImageGlassSample) => {
      if (this.viewingMessage === message) {
        this.imageGlassSample = sample;
        this.updateImageGlassTint();
      }
    }).catch(() => {});
  }

  private closeImage(): void {
    this.imageMenuVisible = false;
    this.viewingImage = '';
    this.viewingMessage = null;
    this.imageGlassSample = null;
  }

  private updateImageGlassTint(): void {
    const sample = this.imageGlassSample;
    const width = this.imageViewportWidth;
    const height = this.imageViewportHeight;
    if (sample === null || width <= 0 || height <= 0) {
      return;
    }
    const fit = Math.min(width / sample.sourceWidth, height / sample.sourceHeight) * this.imageZoom;
    const x = 0.5 + (width / 2 - 38 - this.imageX) / (sample.sourceWidth * fit);
    const y = 0.5 + (this.topInset() + 35 - height / 2 - this.imageY) / (sample.sourceHeight * fit);
    this.imageGlassTint = sample.tintAt(x, y);
  }

  private trackImageTouch(event: TouchEvent): void {
    const points = event.changedTouches.length > 0 ? event.changedTouches : event.touches;
    if (event.type === TouchType.Down) {
      if (this.imageTouches.size === 0 && points.length > 0) {
        this.imageTapBlocked = false;
        this.imageTouchX = points[0].windowX;
        this.imageTouchY = points[0].windowY;
      }
      points.forEach((touch: TouchObject) => { this.imageTouches.add(touch.id); });
      if (this.imageTouches.size > 1 || event.touches.length > 1) {
        this.imageTapBlocked = true;
      }
    } else if (event.type === TouchType.Move || event.type === TouchType.Up) {
      if (points.some((touch: TouchObject): boolean =>
        Math.hypot(touch.windowX - this.imageTouchX, touch.windowY - this.imageTouchY) > 7)) {
        this.imageTapBlocked = true;
      }
      if (event.type === TouchType.Move) {
        return;
      }
      event.changedTouches.forEach((touch: TouchObject) => { this.imageTouches.delete(touch.id); });
      if (event.changedTouches.length === 0) {
        this.imageTouches.clear();
      }
    } else if (event.type === TouchType.Cancel) {
      this.imageTapBlocked = true;
      this.imageTouches.clear();
    }
  }

  private moveImage(x: number, y: number): void {
    const maxX = this.imageViewportWidth * (this.imageZoom - 1) / 2;
    const maxY = this.imageViewportHeight * (this.imageZoom - 1) / 2;
    this.imageX = Math.max(-maxX, Math.min(maxX, x));
    this.imageY = Math.max(-maxY, Math.min(maxY, y));
    this.updateImageGlassTint();
  }

  private async imageExtension(path: string): Promise<string> {
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    try {
      const header = new Uint8Array(12);
      if (await fileIo.read(file.fd, header.buffer) < 12) {
        return '';
      }
      if (header[0] === 0xFF && header[1] === 0xD8 && header[2] === 0xFF) {
        return 'jpg';
      }
      if (header[0] === 0x89 && header[1] === 0x50 && header[2] === 0x4E && header[3] === 0x47) {
        return 'png';
      }
      if (header[0] === 0x47 && header[1] === 0x49 && header[2] === 0x46) {
        return 'gif';
      }
      if (header[8] === 0x57 && header[9] === 0x45 && header[10] === 0x42 && header[11] === 0x50) {
        return 'webp';
      }
      return '';
    } finally {
      await fileIo.close(file);
    }
  }

  private async saveImage(): Promise<void> {
    await this.saveToGallery(this.viewingImage, false);
  }

  private galleryViewerIsOpen(path: string): boolean {
    return this.viewingImage === path || this.viewingVideo?.videoPath === path;
  }

  private async saveToGallery(path: string, video: boolean): Promise<void> {
    if (this.savingImage || !path) {
      return;
    }
    const viewer = this.galleryViewerIsOpen(path);
    const chat = this.selected;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let staged = '';
    this.savingImage = true;
    this.imageFeedback = '';
    try {
      const extension = video ? 'mp4' : await this.imageExtension(path);
      staged = context.cacheDir + '/WhatsAqq-' + Date.now().toString() + '.' + (extension || 'jpg');
      if (extension) {
        await fileIo.copyFile(path, staged);
      } else {
        const bytes = await this.encodePhoto(path, false);
        const file = await fileIo.open(staged, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
        try {
          if (await fileIo.write(file.fd, bytes.buffer) !== bytes.byteLength) {
            throw new Error('Image export was incomplete');
          }
        } finally {
          await fileIo.close(file);
        }
      }
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      const uris = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(staged)],
        [{ fileNameExtension: extension || 'jpg', photoType: video ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE }]);
      if (uris.length > 0) {
        const destination = await fileIo.open(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        try {
          await fileIo.copyFile(staged, destination.fd);
        } finally {
          await fileIo.close(destination);
        }
        if (viewer && this.galleryViewerIsOpen(path)) {
          this.imageFeedback = this.tr('已保存到相册');
        } else if (this.selected === chat) {
          this.feedback = this.tr('已保存到相册');
        }
      }
    } catch (_) {
      const error = video ? this.tr('无法保存视频，请重试。') : this.tr('无法保存图片，请重试。');
      if (viewer && this.galleryViewerIsOpen(path)) {
        this.imageFeedback = error;
      } else if (this.selected === chat) {
        this.feedback = error;
      }
    } finally {
      if (staged) {
        await fileIo.unlink(staged).catch(() => {});
      }
      this.savingImage = false;
    }
  }

  @Builder
  private imageViewerMenu() {
    Menu() {
      MenuItem({ content: this.tr('保存到相册'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrow_down_to_line')) })
        .onClick(() => { void this.saveImage(); });
      MenuItem({ content: this.tr('删除'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')) })
        .contentFontColor('#DF4B55').onClick(() => {
          const message = this.viewingMessage;
          if (message !== null) {
            this.closeImage();
            this.requestMessageAction('message-delete', message);
          }
        });
    }
  }

  @Builder
  private mediaViewerControls(save: () => void, canSave: boolean, tint: string, video: boolean = false) {
    Row({ space: 10 }) {
      if (video) {
        this.iconButton($r('sys.symbol.chevron_left'), this.tr('关闭视频'), () => this.closeVideo());
      }
      Blank();
      if (this.imageFeedback.length > 0) {
        Text(this.imageFeedback).fontColor(Color.White).fontSize(14).maxLines(2);
      }
      Stack() {
        Circle({ width: 46, height: 46 }).fill(tint).hitTestBehavior(HitTestMode.None);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_down_to_line')).fontSize(23).fontColor([Color.White]);
        }.width(46).height(46).borderRadius(23).clip(true)
          .attributeModifier(new HeaderButtonMaterial(false, tint))
          .enabled(canSave && !this.savingImage).accessibilityText(this.tr('保存到相册'))
          .onClick(save);
      }.width(46).height(46);
    }.width('100%').height(54).padding({ left: 15, right: 15 }).alignItems(VerticalAlign.Center);
  }

  @Builder
  private imageViewer() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Image(fileUri.getUriFromPath(this.viewingImage)).width('100%').height('100%')
        .objectFit(ImageFit.Contain).scale({ x: this.imageZoom, y: this.imageZoom })
        .translate({ x: this.imageX, y: this.imageY }).hitTestBehavior(HitTestMode.None);
      Column().width('100%').height('100%').accessibilityText(this.tr('关闭图片'))
        .onTouch((event: TouchEvent) => this.trackImageTouch(event))
        .gesture(GestureGroup(GestureMode.Exclusive,
          PinchGesture({ fingers: 2 })
            .onActionStart(() => {
              this.imageTapBlocked = true;
              this.imageZoomStart = this.imageZoom;
            })
            .onActionUpdate((event: GestureEvent) => {
              this.imageZoom = Math.max(1, Math.min(5, this.imageZoomStart * event.scale));
              this.moveImage(this.imageX, this.imageY);
            }),
          PanGesture({ fingers: 1, distance: 4, isFingerCountLimited: true })
            .onActionStart(() => {
              this.imageTapBlocked = true;
              this.imagePanX = this.imageX;
              this.imagePanY = this.imageY;
            })
            .onActionUpdate((event: GestureEvent) => {
              this.moveImage(this.imagePanX + event.offsetX, this.imagePanY + event.offsetY);
            }),
          TapGesture({ fingers: 1, count: 1, distanceThreshold: 7, isFingerCountLimited: true }).onAction(() => {
            if (!this.imageTapBlocked) {
              this.closeImage();
            }
          })))
        .bindContextMenu(this.imageViewerMenu(), ResponseType.LongPress, {
          systemMaterial: this.menuMaterial,
          onAppear: () => { this.imageMenuVisible = true; this.imageTapBlocked = true; },
          onDisappear: () => { this.imageMenuVisible = false; }
        })
        .onAreaChange((_before: Area, area: Area) => {
          this.imageViewportWidth = Number(area.width);
          this.imageViewportHeight = Number(area.height);
          this.updateImageGlassTint();
        });
      Column() {
        this.titleBar(() => { this.mediaViewerControls(() => { void this.saveImage(); }, true, this.imageGlassTint); }, 54);
      }.width('100%').height(54).margin({ top: this.topInset() + 8 })
        .hitTestBehavior(HitTestMode.Transparent);
    }.width('100%').height('100%').backgroundColor(Color.Black).clip(true)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }

  private toggleVideoPlayback(): void {
    if (this.videoPlaying) {
      this.videoController.pause();
    } else {
      if (this.videoDuration > 0 && this.videoPosition >= this.videoDuration) {
        this.videoController.setCurrentTime(0, SeekMode.Accurate);
      }
      this.videoController.start();
    }
  }

  @Builder
  private videoPlaybackControls() {
    Column({ space: 9 }) {
      Slider({ value: Math.min(this.videoPosition, this.videoDuration), min: 0,
        max: Math.max(1, this.videoDuration), step: 1, style: SliderStyle.OutSet })
        .width('100%').height(34).trackThickness(4).trackColor('#455056')
        .selectedColor(Color.White).blockColor(Color.White).blockSize({ width: 17, height: 17 })
        .enabled(this.videoPrepared && this.videoDuration > 0)
        .onChange((value: number, mode: SliderChangeMode) => {
          this.videoPosition = value;
          this.videoScrubbing = mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving;
          if (!this.videoScrubbing) {
            this.videoController.setCurrentTime(value, SeekMode.Accurate);
          }
        });
      Row() {
        Text(this.durationLabel(this.videoPosition)).fontColor('#DDE4E8').fontSize(14);
        Blank();
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.videoPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(24).fontColor([Color.White]);
        }.width(50).height(50).backgroundColor('#253039').border({ width: '1px', color: '#55626A' })
          .enabled(this.videoPrepared).accessibilityText(this.videoPlaying ? this.tr('暂停') : this.tr('播放'))
          .onClick(() => this.toggleVideoPlayback());
        Blank();
        Text(this.durationLabel(this.videoDuration)).fontColor('#DDE4E8').fontSize(14);
      }.width('100%').alignItems(VerticalAlign.Center);
    }.width('100%').padding({ left: 24, right: 24, top: 10, bottom: 13 }).backgroundColor('#101416');
  }

  @Builder
  private videoViewer(message: ChatMessage) {
    Column() {
      this.titleBar(() => {
        this.mediaViewerControls(() => { void this.saveToGallery(message.videoPath, true); },
          Boolean(message.videoPath), '#66A0A9AF', true);
      }, 54);
      Stack() {
        if (message.videoPath && this.videoState !== 'failed') {
          Video({ src: fileUri.getUriFromPath(message.videoPath), controller: this.videoController })
            .width('100%').height('100%').objectFit(ImageFit.Contain).autoPlay(true).controls(false)
            .onPrepared((info: PreparedInfo) => {
              this.videoDuration = info.duration > 0 ? info.duration : message.videoSeconds;
              this.videoPrepared = true;
            })
            .onStart(() => { this.videoPlaying = true; })
            .onPause(() => { this.videoPlaying = false; })
            .onFinish(() => {
              this.videoPlaying = false;
              this.videoPosition = this.videoDuration;
            })
            .onUpdate((info: PlaybackInfo) => {
              if (!this.videoScrubbing) {
                this.videoPosition = info.time;
              }
            })
            .onError(() => {
              this.videoPrepared = false;
              this.videoState = 'failed';
            });
        } else {
          Column({ space: 12 }) {
            if (message.videoPoster) {
              Image(fileUri.getUriFromPath(message.videoPoster)).width(220).height(152).objectFit(ImageFit.Contain).borderRadius(10);
            }
            if (this.videoState !== 'failed') {
              LoadingProgress().width(26).height(26).color(Color.White);
            }
            Text(this.videoState === 'failed' ? this.tr('无法加载视频，请重试。') :
              this.videoState === 'history' ? this.tr('正在从 iPhone 获取视频…') : this.tr('正在加载视频…'))
              .fontSize(15).fontColor(Color.White).textAlign(TextAlign.Center);
            if (this.videoState === 'failed') {
              Button(this.tr('重试')).enabled(this.status === 'online' || Boolean(message.videoPath))
                .onClick(() => this.retryVideo(message));
            }
          }.width('100%').height('100%').padding(20).justifyContent(FlexAlign.Center);
        }
      }.width('100%').layoutWeight(1);
      if (message.videoPath && this.videoState !== 'failed') {
        this.videoPlaybackControls();
      }
    }.width('100%').height('100%').backgroundColor(Color.Black)
      .padding({ top: this.topInset(), bottom: this.bottomInset() })
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }

  private messageSharedContact(contact: SharedContact): void {
    const id = contact.number + '@s.whatsapp.net';
    const chat = this.chats.find((item: ChatRow): boolean => item.id === id);
    if (chat !== undefined) {
      this.openChat(chat);
    } else {
      this.composeSearch = '+' + contact.number;
      this.composeState = 'idle';
      this.panel = 'compose';
      this.findContact(contact.number);
    }
  }

  private async showSharedContact(contact: SharedContact): Promise<void> {
    const canMessage = Boolean(contact.number);
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: contact.name || this.tr('联系人'),
        message: contact.phone || this.tr('联系人'),
        buttons: canMessage
          ? [{ text: this.tr('取消'), color: MUTED }, { text: this.tr('发消息'), color: ACTION_GREEN }]
          : [{ text: this.tr('关闭'), color: ACTION_GREEN }]
      });
      if (canMessage && result.index === 1) {
        this.messageSharedContact(contact);
      }
    } catch (_) {
      // The dialog was dismissed.
    }
  }

  @Builder
  private contactCard(contact: SharedContact) {
    Column() {
      Row({ space: 9 }) {
        this.avatar(contact.name || contact.phone, 35, contact.number ? contact.number + '@s.whatsapp.net' : '');
        Text(contact.name || contact.phone || this.tr('联系人')).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(BUBBLE_TEXT).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([BUBBLE_META]);
      }.width('100%').padding({ top: 5, bottom: 8 }).onClick(() => { void this.showSharedContact(contact); });
      if (contact.number) {
        Divider().strokeWidth('1px').color(ROW_SEPARATOR);
        Button(this.tr('发消息'), { type: ButtonType.Normal }).height(36).width('100%')
          .fontSize(14).fontColor(ACTION_GREEN).backgroundColor(Color.Transparent)
          .onClick(() => this.messageSharedContact(contact));
      }
    }.width(238).constraintSize({ maxWidth: '100%' });
  }

  @Builder
  private pollCard(poll: SharedPoll) {
    Column({ space: 9 }) {
      Text(poll.title).fontSize(16).fontWeight(FontWeight.Bold).fontColor(BUBBLE_TEXT);
      Text(poll.multiple ? this.tr('可以选择多个选项') : this.tr('只能选择一个选项'))
        .fontSize(12).fontColor(BUBBLE_META);
      ForEach(poll.options, (option: string) => {
        Row({ space: 9 }) {
          Circle({ width: 15, height: 15 }).fill(Color.Transparent).stroke(BUBBLE_META).strokeWidth(1.3);
          Text(option).fontSize(15).fontColor(BUBBLE_TEXT).layoutWeight(1);
        }.width('100%').padding({ top: 3, bottom: 4 });
      }, (_option: string, index: number): string => index.toString());
    }.width(238).constraintSize({ maxWidth: '100%' }).alignItems(HorizontalAlign.Start);
  }

  @Builder
  private messageBubble(row: MessageRow) {
    Column({ space: 4 }) {
      if (row.tailed && !row.message.outgoing && row.message.chat.endsWith('@g.us')) {
        Text(this.groupSender(row.message)).fontSize(13).fontWeight(FontWeight.Bold).fontColor(INK)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      if (row.message.quote.length > 0) {
        Column({ space: 4 }) {
          Text(this.tr('引用消息')).fontSize(11).fontWeight(FontWeight.Bold).fontColor($r('app.color.zap_quote_accent'));
          Text(this.localizeMediaPreview(row.message.quote)).fontSize(13).fontColor(BUBBLE_META).maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }.alignItems(HorizontalAlign.Start).padding({ left: 9, right: 9, top: 6, bottom: 6 })
          .backgroundColor($r('app.color.zap_quote')).borderRadius(6)
          .borderWidth({ left: 3 }).borderColor($r('app.color.zap_quote_accent'));
      }
      if (this.isImage(row.message)) {
        this.photoBubble(row.message);
      } else if (this.isVideo(row.message)) {
        this.videoBubble(row.message);
      } else if (row.message.location !== undefined) {
        ChatLocationCard({ location: row.message.location, locationLabel: this.tr('位置'),
          openLabel: this.tr('在地图中打开'), failureLabel: this.tr('无法打开地图。') });
        Row() { this.bubbleMetadata(row.message); }.alignSelf(ItemAlign.End);
      } else if (row.message.contacts && row.message.contacts.length > 0) {
        ForEach(row.message.contacts, (contact: SharedContact) => {
          this.contactCard(contact);
        }, (_contact: SharedContact, index: number): string => index.toString());
        Row() { this.bubbleMetadata(row.message); }.alignSelf(ItemAlign.End);
      } else if (row.message.poll !== undefined) {
        this.pollCard(row.message.poll);
        Row() { this.bubbleMetadata(row.message); }.alignSelf(ItemAlign.End);
      } else if (this.compactMessage(row.message)) {
        Row({ space: 7 }) {
          this.bubbleText(row.message);
          this.bubbleMetadata(row.message);
        }.alignItems(VerticalAlign.Bottom);
      } else {
        this.bubbleText(row.message);
        this.messageYoutubePreviews(row.message.text);
        Row() { this.bubbleMetadata(row.message); }.alignSelf(ItemAlign.End);
      }
    }.alignItems(HorizontalAlign.Start)
      .padding((this.isImage(row.message) || this.isVideo(row.message)) ? 0 : { top: 6, left: 10, right: 10, bottom: 5 })
      .backgroundColor((this.isImage(row.message) || this.isVideo(row.message)) ? Color.Transparent : this.bubbleFill(row.message.outgoing))
      .borderRadius({
        topLeft: row.tailed && !row.message.outgoing ? 2 : BUBBLE_RADIUS,
        topRight: row.tailed && row.message.outgoing ? 2 : BUBBLE_RADIUS,
        bottomLeft: BUBBLE_RADIUS,
        bottomRight: BUBBLE_RADIUS
      });
  }

  @Builder
  private reactionBadge(emoji: string) {
    Row() {
      Text(emoji).fontSize(14).lineHeight(20).maxLines(1).textAlign(TextAlign.Center);
    }.height(22).constraintSize({ minWidth: 28 }).padding({ left: 5, right: 5 })
      .justifyContent(FlexAlign.Center).backgroundColor($r('app.color.zap_composer'))
      .border({ width: '1px', color: ROW_SEPARATOR }).borderRadius(11)
      .margin({ left: 9, top: -5 }).zIndex(1);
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
                  Text(this.displayDay(row.message.timestamp))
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
                  Column() {
                    if (this.isImage(row.message) || this.isVideo(row.message)) {
                      this.messageBubble(row);
                    } else {
                      Column() { this.messageBubble(row); }
                        .alignItems(HorizontalAlign.Start)
                        .bindContextMenu(this.bubbleMenu(row.message), ResponseType.LongPress, {
                          systemMaterial: this.menuMaterial, preview: MenuPreviewMode.IMAGE
                        });
                    }
                    if (row.message.reaction.length > 0) {
                      this.reactionBadge(row.message.reaction);
                    }
                  }.alignItems(HorizontalAlign.Start).clip(false).constraintSize({
                    maxWidth: !row.message.outgoing && row.message.chat.endsWith('@g.us') ? '76%' : '83%'
                  }).parallelGesture(PanGesture({ fingers: 1, direction: PanDirection.Left, distance: 14 })
                    .onActionEnd((event: GestureEvent) => {
                      if (event.offsetX <= -36 && -event.offsetX > Math.abs(event.offsetY) * 1.5) {
                        this.startReply(row.message);
                      }
                    }));
                }.width('100%').alignItems(VerticalAlign.Bottom)
                  .justifyContent(row.message.outgoing ? FlexAlign.End : FlexAlign.Start);
              }.width('100%');
            }
          }, (row: MessageRow): string =>
            JSON.stringify([row.message.id, row.message.outgoing, row.message.author, row.day,
              row.tailed, row.message.delivery, row.message.sender, row.message.groupDelivered, row.message.groupRead, row.message.reaction, row.message.editedAt, row.message.hasImage, row.message.imagePath,
              row.message.hasVideo, row.message.videoPoster, row.message.videoPath, row.message.videoSeconds, structuredMessageKey(row.message)]));
        }.width('100%').height('100%').padding({ left: 13, right: 13 })
          .contentStartOffset(66 + this.topInset()).contentEndOffset(this.chatInputInset + this.chatBottomInset() + 10)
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
            Button(this.tr('从 iPhone 加载历史'))
              .fontSize(13).fontColor(INK).backgroundColor(WHITE)
              .onClick(() => this.loadHistory(true));
          }
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).hitTestBehavior(HitTestMode.Transparent);
      }
      if (this.showLatest) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(19).fontColor([INK]);
        }.width(42).height(42).backgroundColor(WHITE).border({ width: 1, color: LINE })
          .margin({ right: 15, bottom: this.chatInputInset + this.chatBottomInset() + 12 }).accessibilityText(this.tr('回到最新消息'))
          .onClick(() => this.scrollToLatest());
      }
    }.width('100%').height('100%')
      .onClick(() => this.dismissComposerTray())
      .onAreaChange((_previous: Area, current: Area) => {
        this.conversationWidth = Number(current.width);
      });
  }

  private chatBottomInset(): number {
    return this.keyboardHeight > 0 ? 0 : this.bottomInset();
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
        .padding({ top: this.topInset(), bottom: this.chatBottomInset() }).hitTestBehavior(HitTestMode.Transparent);
    }.width('100%').layoutWeight(1);
  }

  @Builder
  private messageInfo(message: ChatMessage) {
    Column({ space: 14 }) {
      Text(this.tr('消息信息')).fontSize(27).fontWeight(FontWeight.Bold).fontColor(INK);
      Text(this.localizeMediaPreview(message.text)).fontSize(16).fontColor(INK).textAlign(TextAlign.Start)
        .width('100%').maxLines(5).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding(14).backgroundColor(MINT).borderRadius(13);
      Text(this.displayDay(message.timestamp) + ' ' + messageClock(message.timestamp, this.appLocale)).fontSize(13).fontColor(MUTED);
      if (message.chat.endsWith('@g.us')) {
        Text(this.tr('已确认送达的成员：{0}', message.groupDelivered.toString())).fontSize(16).fontColor(INK);
        Text(this.tr('已确认已读的成员：{0}', message.groupRead.toString())).fontSize(16).fontColor(INK);
      } else {
        Text(message.delivery >= 3 ? this.tr('已读') : message.delivery === 2 ? this.tr('已送达') :
          message.delivery === 1 ? this.tr('已发送') : this.tr('送达回执未同步'))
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
              Text(this.activeGroup.current ? this.tr('成员数：{0}', this.activeGroup.total.toString())
                : this.activeGroup.from_messages ? this.tr('已同步的发言人数：{0}', this.activeGroup.total.toString())
                : this.tr('已同步的成员数：{0}', this.activeGroup.total.toString())).fontSize(15).fontColor(MUTED);
              if (this.activeGroup.description.length > 0) {
                Text(this.activeGroup.description).fontSize(15).fontColor(INK).textAlign(TextAlign.Center);
              }
            } else if (this.groupInfoFailed) {
              Button(this.tr('重新加载群聊信息')).fontSize(14).backgroundColor(INK).fontColor(WHITE)
                .onClick(() => this.openChatInfo());
            } else {
              LoadingProgress().height(24).width(24).color(INK).accessibilityText(this.tr('正在加载群聊信息'));
            }
          }
        }.width('100%').padding({ left: 20, right: 20, top: 30, bottom: 18 });
      }
      ForEach(this.activeGroup?.members ?? [], (member: GroupMember) => {
        ListItem() {
          Row({ space: 12 }) {
            this.avatar(member.name || this.tr('群成员'), 40, member.id);
            Text(member.name || this.tr('群成员')).fontSize(16).fontColor(INK).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (member.admin) {
              Text(this.tr('群管理员')).fontSize(12).fontColor(MUTED);
            }
          }.width('100%').padding({ left: 14, right: 14, top: 8, bottom: 8 });
        }
      }, (member: GroupMember): string => member.id);
    }.layoutWeight(1).width('100%').padding({ left: 12, right: 12, bottom: 14 })
      .scrollBar(BarState.Off).backgroundColor(WHITE);
  }

  @Builder
  private chatWallpaper() {
    Stack() {
      // Rasterized light and dark tints of ZapFast's assets/wallpaper.svg.
      Column().width('100%').height('100%').backgroundColor(this.chatBackdrop())
        .backgroundImage(this.wallpaperPicture || (this.wallpaperDoodles ? $r('app.media.zapfast_wallpaper') : ''),
          this.wallpaperPicture ? ImageRepeat.NoRepeat : ImageRepeat.XY)
        .backgroundImageSize(this.wallpaperPicture ? ImageSize.Cover : { width: 374, height: 666 });
      if (!this.wallpaperPicture && this.wallpaperTint()) {
        Column().width('100%').height('100%').backgroundColor(this.wallpaperTint())
          .opacity(this.wallpaperDoodles ? 0.55 : 1);
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }

  @Builder
  private appContent() {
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
            if (!this.showingInfo && this.receiptInfo === null) {
              this.chatWallpaper();
            }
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
              .backgroundColor(this.showingInfo || this.receiptInfo !== null ? WHITE : Color.Transparent)
              .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
          }
          if (this.viewingImage.length > 0) {
            this.imageViewer();
          } else if (this.viewingVideo !== null) {
            this.videoViewer(this.viewingVideo);
          }
        }.layoutWeight(1).width('100%');
      } else if (this.openingLocal) {
        Column({ space: 12 }) {
          LoadingProgress().width(28).height(28).color(INK);
          Text(this.tr('正在打开本地会话')).fontSize(15).fontColor(MUTED);
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        Column() {
          this.header();
          this.pairing();
        }.width('100%').layoutWeight(1).padding({ top: this.topInset(), bottom: this.bottomInset() });
      }
    }.width('100%').height('100%')
      .backgroundColor(this.selected.length > 0 && this.panel.length === 0
        ? this.chatBackdrop() : this.tab === PROFILE_TAB && this.panel.length === 0 ? PAPER : WHITE)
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

  build() {
    Stack() {
      if (this.languageReady) {
        // Cached tab and list builders must pick up the newly selected locale.
        ForEach([this.appLocale], (_locale: string) => {
          this.appContent();
        }, (locale: string): string => locale);
      }
    }.width('100%').height('100%').backgroundColor(WHITE)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
