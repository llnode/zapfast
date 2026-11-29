import { common } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';
import { util } from '@kit.ArkTS';

export type AppStrings = Record<string, string>;

export class AppLanguage {
  readonly tag: string;
  readonly name: string;

  constructor(tag: string, name: string) {
    this.tag = tag;
    this.name = name;
  }
}

export const APP_LANGUAGES: AppLanguage[] = [
  new AppLanguage('system', ''),
  new AppLanguage('zh-Hans', '简体中文'),
  new AppLanguage('zh-Hant', '繁體中文'),
  new AppLanguage('en-US', 'English (US)'),
  new AppLanguage('en-GB', 'English (UK)'),
  new AppLanguage('de-DE', 'Deutsch'),
  new AppLanguage('es-ES', 'Español'),
  new AppLanguage('fr-FR', 'Français'),
  new AppLanguage('it-IT', 'Italiano'),
  new AppLanguage('ja-JP', '日本語'),
  new AppLanguage('ko-KR', '한국어'),
  new AppLanguage('nl-NL', 'Nederlands'),
  new AppLanguage('pl-PL', 'Polski'),
  new AppLanguage('pt-PT', 'Português'),
  new AppLanguage('ru-RU', 'Русский')
];

export function resolveAppLocale(choice: string): string {
  const source = choice === 'system' ? i18n.System.getSystemLanguage() : choice;
  const parts = source.toLowerCase().replace(/_/g, '-').split('-');
  if (parts[0] === 'zh') {
    return parts.includes('hant') || (!parts.includes('hans') &&
      (parts.includes('tw') || parts.includes('hk') || parts.includes('mo'))) ? 'zh-Hant' : 'zh-Hans';
  }
  if (parts[0] === 'en') {
    return parts.includes('gb') ? 'en-GB' : 'en-US';
  }
  return APP_LANGUAGES.find((language: AppLanguage): boolean => language.tag.startsWith(parts[0] + '-'))?.tag ?? 'en-US';
}

export async function readAppStrings(context: common.UIAbilityContext, locale: string): Promise<AppStrings> {
  if (locale === 'zh-Hans') {
    return {};
  }
  const bytes = await context.resourceManager.getRawFileContent('locales/' + locale + '.json');
  return JSON.parse(new util.TextDecoder('utf-8').decodeWithStream(bytes)) as AppStrings;
}
