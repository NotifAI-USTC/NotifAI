import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { DeadlineStore } from './DeadlineStore';

export default class DeadlineFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const store = new DeadlineStore(this.context);
    const id = want.parameters?.[formInfo.FormParam.IDENTITY_KEY] as string;
    store.track(id, true);
    return store.binding();
  }

  async onUpdateForm(formId: string): Promise<void> {
    await formProvider.updateForm(formId, new DeadlineStore(this.context).binding());
  }

  async onRemoveForm(formId: string): Promise<void> {
    await new DeadlineStore(this.context).track(formId, false);
  }
}
