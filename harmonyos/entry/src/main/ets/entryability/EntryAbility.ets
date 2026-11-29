import { Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { chatNotifications, NOTIFICATION_TARGET } from '../service/ChatNotifications';

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined;

  onCreate(want: Want): void {
    AppStorage.setOrCreate(NOTIFICATION_TARGET, '');
    chatNotifications.start(this.context);
    chatNotifications.acceptWant(want);
  }

  onNewWant(want: Want): void {
    chatNotifications.acceptWant(want);
  }

  onForeground(): void {
    chatNotifications.setForeground(true);
  }

  onBackground(): void {
    chatNotifications.setForeground(false);
  }

  onDestroy(): void {
    chatNotifications.stop();
  }

  onConfigurationUpdate(config: Configuration): void {
    if (config.colorMode !== undefined) {
      AppStorage.setOrCreate('whatsaqqColorMode', config.colorMode);
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    AppStorage.setOrCreate('whatsaqqColorMode',
      this.context.config.colorMode ?? ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    void this.loadWindow(stage);
  }

  onWindowStageDestroy(): void {
    this.mainWindow?.off('avoidAreaChange');
    this.mainWindow?.off('keyboardHeightChange');
    this.mainWindow = undefined;
  }

  private async loadWindow(stage: window.WindowStage): Promise<void> {
    AppStorage.setOrCreate('whatsaqqTopInset', 0);
    AppStorage.setOrCreate('whatsaqqBottomInset', 0);
    AppStorage.setOrCreate('whatsaqqKeyboardHeight', 0);
    try {
      const mainWindow = await stage.getMainWindow();
      await mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000'
      });
      await mainWindow.setWindowLayoutFullScreen(true);
      this.mainWindow = mainWindow;
      this.updateInsets(mainWindow);
      mainWindow.on('avoidAreaChange', () => this.updateInsets(mainWindow));
      mainWindow.on('keyboardHeightChange', (height: number) => {
        AppStorage.setOrCreate('whatsaqqKeyboardHeight', Math.max(0, height));
      });
    } catch (_) {
      hilog.warn(0x0000, 'WhatsAqq', 'Could not configure the immersive window');
    }
    stage.loadContent('pages/Index', (error) => {
      if (error.code) {
        hilog.error(0x0000, 'WhatsAqq', 'Unable to load the app window: %{public}d', error.code);
      }
    });
  }

  private updateInsets(mainWindow: window.Window): void {
    const system = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const indicator = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    AppStorage.setOrCreate('whatsaqqTopInset', Math.max(0, system.topRect.height));
    AppStorage.setOrCreate('whatsaqqBottomInset', Math.max(0, system.bottomRect.height, indicator.bottomRect.height));
  }
}
