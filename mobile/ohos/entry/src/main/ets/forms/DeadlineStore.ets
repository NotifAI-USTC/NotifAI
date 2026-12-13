import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { formBindingData, formProvider } from '@kit.FormKit';

export class DeadlineStore {
  private store: preferences.Preferences;

  constructor(context: common.Context) {
    this.store = preferences.getPreferencesSync(context, { name: 'desktop' });
  }

  ids(): string[] {
    return this.store.getSync('forms', []) as string[];
  }

  async track(id: string, added: boolean): Promise<void> {
    const ids = this.ids().filter((item: string): boolean => item !== id);
    if (added) ids.push(id);
    if (ids.length === 0) this.store.deleteSync('forms');
    else this.store.putSync('forms', ids);
    await this.store.flush();
  }

  binding(): formBindingData.FormBindingData {
    const day = this.store.getSync('day', '') as string;
    const date = this.store.getSync('date', '') as string;
    const label = day === new Date().toDateString() ? date || '30 天内暂无截止' : '打开日历更新';
    return formBindingData.createFormBindingData({ deadlineLabel: label });
  }

  async update(date: string): Promise<void> {
    this.store.putSync('day', new Date().toDateString());
    this.store.putSync('date', date);
    await this.store.flush();
    const data = this.binding();
    for (const id of this.ids()) {
      try {
        await formProvider.updateForm(id, data);
      } catch {
        // Another host may still be available when one instance was removed.
        continue;
      }
    }
  }
}
