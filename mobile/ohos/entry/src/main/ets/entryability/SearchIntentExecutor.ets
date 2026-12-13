import { insightIntent, InsightIntentExecutor } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { DesktopBridge } from '../bridge/DesktopBridge';

// JumpFunctionPage is discoverable from API 18. Its foreground executor
// itself is available at our API 17 minimum; older systems use the shortcut.
export default class SearchIntentExecutor extends InsightIntentExecutor {
  async onExecuteInUIAbilityForegroundMode(name: string, param: Record<string, Object>,
    _pageLoader: window.WindowStage): Promise<insightIntent.ExecuteResult> {
    if (name !== 'JumpFunctionPage' || param['pageId'] !== 'search') {
      return { code: -1, result: {} };
    }
    DesktopBridge.shared.search();
    return { code: 0, result: {} };
  }
}
