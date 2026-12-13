let storage = new LocalStorage();

@Entry(storage)
@Component
struct Deadline {
  @LocalStorageProp('deadlineLabel') deadlineLabel: string = '打开日历更新';

  build() {
    Column({ space: 8 }) {
      Text($r('app.string.deadline_label')).fontSize(15).fontColor('#96F2D7')
      Text(this.deadlineLabel).fontSize(19).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
    }
    .width('100%').height('100%').padding(12).justifyContent(FlexAlign.Center)
    .backgroundColor('#162552')
    .onClick(() => {
      postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { desktop: 'calendar' } });
    })
  }
}
