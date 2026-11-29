import { common, Want, wantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import native from 'libwhatsaqq.so';

export interface NotificationTarget {
  account: string;
  chat: string;
}

interface ChatNotification extends NotificationTarget {
  timestamp: number;
}

export const NOTIFICATION_TARGET = 'whatsaqqNotificationTarget';

function notificationId(target: NotificationTarget): number {
  const address = target.account + '/' + target.chat;
  let hash = 0x811c9dc5;
  for (let index = 0; index < address.length; index++) {
    hash = Math.imul(hash ^ address.charCodeAt(index), 0x01000193);
  }
  return (hash & 0x7fffffff) || 1;
}

class ChatNotifications {
  private context: common.UIAbilityContext | undefined;
  private timer: number = -1;
  private foreground: boolean = false;
  private chat: string = '';
  private account: string = '';
  private body: string = '收到新消息';
  private asked: boolean = false;

  start(context: common.UIAbilityContext): void {
    this.context = context;
    if (this.timer < 0) {
      this.timer = setInterval(() => this.poll(), 900);
    }
  }

  stop(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.foreground = false;
    this.context = undefined;
    this.poll();
  }

  setForeground(foreground: boolean): void {
    this.foreground = foreground;
    this.poll();
  }

  setView(account: string, chat: string, body: string): void {
    const previousAccount = this.account;
    const changed = this.chat !== chat || previousAccount !== account;
    this.account = account;
    this.chat = chat;
    this.body = body;
    this.poll();
    if (previousAccount && previousAccount !== account) {
      void notificationManager.cancelAll().catch(() => {});
    } else if (changed && account && chat && this.foreground) {
      void notificationManager.cancel(notificationId({ account: account, chat: chat })).catch(() => {});
    }
  }

  acceptWant(want: Want): void {
    const account = want.parameters?.['whatsaqqNotificationAccount'];
    const chat = want.parameters?.['whatsaqqNotificationChat'];
    const address = /^[0-9]+(?:[-:][0-9]+)?@(?:s\.whatsapp\.net|lid|g\.us)$/;
    if (typeof account === 'string' && typeof chat === 'string' && account.length < 128 && chat.length < 128 &&
      address.test(account) && address.test(chat)) {
      const target: NotificationTarget = { account: account, chat: chat };
      AppStorage.setOrCreate(NOTIFICATION_TARGET, JSON.stringify(target));
    }
  }

  async configure(context: common.UIAbilityContext): Promise<void> {
    if (await notificationManager.isNotificationEnabled() || this.asked) {
      await notificationManager.openNotificationSettingsWithResult(context);
    } else {
      this.asked = true;
      await notificationManager.requestEnableNotification(context);
    }
  }

  private reading(): string {
    return this.foreground ? this.chat : '';
  }

  private poll(): void {
    if (typeof native.notifications !== 'function') {
      return;
    }
    const events = native.notifications(this.reading());
    if (events && this.context !== undefined) {
      void this.publish(this.context, JSON.parse(events) as ChatNotification[]);
    }
  }

  private async publish(context: common.UIAbilityContext, events: ChatNotification[]): Promise<void> {
    try {
      if (!await notificationManager.isNotificationEnabled()) {
        return;
      }
      for (const event of events) {
        if (event.account !== this.account || event.chat === this.reading() || Date.now() / 1000 - event.timestamp > 60) {
          continue;
        }
        const id = notificationId(event);
        const agent = await wantAgent.getWantAgent({
          wants: [{
            bundleName: context.abilityInfo.bundleName,
            abilityName: context.abilityInfo.name,
            parameters: { whatsaqqNotificationAccount: event.account, whatsaqqNotificationChat: event.chat }
          }],
          operationType: wantAgent.OperationType.START_ABILITY,
          requestCode: id,
          wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        });
        if (event.account === this.account && event.chat !== this.reading()) {
          await notificationManager.publish({
            id: id,
            notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
            tapDismissed: true,
            wantAgent: agent,
            content: {
              notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
              normal: { title: 'WhatsAqq', text: this.body }
            }
          });
        }
      }
    } catch (_) {
      // Permission and system notification service availability may change while publishing.
    }
  }
}

export const chatNotifications = new ChatNotifications();
