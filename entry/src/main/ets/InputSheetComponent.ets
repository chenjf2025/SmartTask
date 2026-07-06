// ==========================================
// InputSheetComponent.ets
// AI 输入与确认半模态组件 (bindSheet)
// 状态机: Input(0) → Loading(1) → Confirm(2)
// ==========================================

import { TaskItem, TaskStatus, ParsedTask } from './TaskModel';

@CustomDialog
// 注: HarmonyOS NEXT 的"半模态"通过 .bindSheet() 实现, 而非传统 CustomDialog,
// 这里写成 @Component 形式给首页用 bindSheet 嵌入, 不弹 CustomDialog
@Component
export struct InputSheetComponent {
  // 由父组件传入的回调: 用户确认保存时调用, 把新 TaskItem 传给首页
  onConfirm: (task: TaskItem) => void = () => {};

  // 半模态内部状态机
  @State currentStep: number = 0;        // 0:Input  1:Loading  2:Confirm
  @State inputText: string = '';
  @State parsed: ParsedTask = new ParsedTask();

  // Confirm 阶段的子任务输入缓冲
  @State newSubTaskText: string = '';

  // 控件引用 (用于 TextArea 自动聚焦)
  private textAreaController: TextAreaController = new TextAreaController();

  // ==========================================
  // 模拟 AI 解析 (setTimeout 1.5s)
  // ==========================================
  private mockAiParse(text: string): ParsedTask {
    // 极简关键词解析 (生产环境替换为真实 LLM API)
    let title = text.trim();
    let deadline: number | null = null;
    let priority = 0;

    // 时间解析: "明天下午三点" "下午3点" "今天5点"
    const now = new Date();
    const hourMatch = text.match(/(\d{1,2})\s*[点:：]/);
    const isTomorrow = /明天|明日/.test(text);
    const isToday = /今天/.test(text);
    const isAfternoon = /下午|傍晚/.test(text);

    if (hourMatch) {
      let hour = parseInt(hourMatch[1]);
      if (isAfternoon && hour < 12) hour += 12;

      const target = new Date(now);
      if (isTomorrow) target.setDate(target.getDate() + 1);
      target.setHours(hour, 0, 0, 0);
      deadline = target.getTime();
    }

    // 优先级解析
    if (/紧急|急|马上|立刻/.test(text)) priority = 2;
    else if (/重要|重要提醒|记得/.test(text)) priority = 1;

    // 子任务解析 (以"、"或","分隔)
    const subTasks: string[] = [];
    if (/[、,]/.test(title)) {
      const parts = title.split(/[、,]/).map(s => s.trim()).filter(s => s.length > 0);
      if (parts.length > 1) {
        title = parts[0];
        subTasks.push(...parts.slice(1));
      }
    }

    // AI 精炼标题: 去掉时间词
    title = title
      .replace(/明天下午?\s*\d{1,2}[点:：]?\d{0,2}[分]?(提醒)?/g, '')
      .replace(/今天下午?\s*\d{1,2}[点:：]?\d{0,2}[分]?(提醒)?/g, '')
      .replace(/紧急|重要|记得|提醒我/g, '')
      .trim();

    if (!title) title = '新任务';

    return new ParsedTask({ title, subTasks, deadline, reminder: deadline, priority });
  }

  private async startAiParse() {
    if (!this.inputText.trim()) return;
    this.currentStep = 1; // 切到 Loading

    // 模拟 1.5s 网络请求
    setTimeout(() => {
      this.parsed = this.mockAiParse(this.inputText);
      this.currentStep = 2; // 切到 Confirm
    }, 1500);
  }

  // 用户点击"确认保存"
  private handleConfirm() {
    const task = new TaskItem({
      title: this.parsed.title,
      subTasks: [...this.parsed.subTasks],
      deadline: this.parsed.deadline,
      reminder: this.parsed.reminder,
      priority: this.parsed.priority,
      status: TaskStatus.TODO
    });
    this.onConfirm(task);
    this.resetSheet();
  }

  private handleReinput() {
    this.currentStep = 0; // 回到 Input
    this.parsed = new ParsedTask();
  }

  private resetSheet() {
    this.currentStep = 0;
    this.inputText = '';
    this.parsed = new ParsedTask();
    this.newSubTaskText = '';
  }

  // 时间戳 → 显示字符串
  private formatDateTime(ts: number | null): string {
    if (ts === null) return '未设置';
    const d = new Date(ts);
    const pad = (n: number) => n < 10 ? `0${n}` : `${n}`;
    return `${d.getMonth() + 1}月${d.getDate()}日 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  // ==========================================
  // 子组件: 删除子任务按钮
  // ==========================================
  @Builder
  SubTaskRow(text: string, index: number) {
    Row({ space: 12 }) {
      Text(`${index + 1}.`)
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'))
        .width(20);
      Text(text)
        .fontSize(15)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1);
      Text('×')
        .fontSize(20)
        .fontColor($r('app.color.text_secondary'))
        .onClick(() => {
          this.parsed.subTasks.splice(index, 1);
        });
    }
    .width('100%')
    .padding({ top: 8, bottom: 8 });
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        Text(this.currentStep === 0 ? '新建任务' : this.currentStep === 1 ? '处理中' : '确认任务')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1);
        Text('×')
          .fontSize(28)
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => this.resetSheet())
          .padding(8);
      }
      .width('100%')
      .padding({ left: 24, right: 16, top: 16, bottom: 12 });

      Divider()
        .color($r('app.color.divider'))
        .height(1);

      // ==========================================
      // State 1: Input 录入模式
      // ==========================================
      if (this.currentStep === 0) {
        Column({ space: 16 }) {
          TextArea({
            placeholder: '有什么想记下来的？比如：明天下午三点提醒我交物业费',
            controller: this.textAreaController
          })
            .placeholderColor($r('app.color.text_secondary'))
            .fontSize(16)
            .fontColor($r('app.color.text_primary'))
            .backgroundColor(Color.Transparent)
            .height(160)
            .width('100%')
            .border({ width: 0 })
            .onChange((value: string) => {
              this.inputText = value;
            });

          Blank();

          // 右下角发送按钮
          Row() {
            Blank();
            Button() {
              Text('发送')
                .fontSize(16)
                .fontColor(Color.White)
                .fontWeight(FontWeight.Medium);
            }
            .backgroundColor(this.inputText.trim() ? $r('app.color.accent') : $r('app.color.disabled'))
            .height(44)
            .width(96)
            .borderRadius(22)
            .enabled(!!this.inputText.trim())
            .onClick(() => this.startAiParse());
          }
          .width('100%')
          .padding({ bottom: 8 });
        }
        .padding({ left: 24, right: 24, top: 16 })
        .layoutWeight(1);
      }
      // ==========================================
      // State 2: Loading 处理模式
      // ==========================================
      else if (this.currentStep === 1) {
        Column({ space: 16 }) {
          Blank();
          LoadingProgress()
            .width(48)
            .height(48)
            .color($r('app.color.accent'));
          Text('AI 正在思考如何安排...')
            .fontSize(16)
            .fontColor($r('app.color.text_secondary'));
          Blank();
        }
        .width('100%')
        .layoutWeight(1);
      }
      // ==========================================
      // State 3: Confirm 修改与确认模式
      // ==========================================
      else {
        Scroll() {
          Column({ space: 20 }) {
            // 任务标题
            Column({ space: 8 }) {
              Text('任务标题')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'));
              TextInput({ text: this.parsed.title })
                .fontSize(16)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor(Color.Transparent)
                .border({ width: 0 })
                .onChange((value: string) => {
                  this.parsed.title = value;
                });
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%');

            Divider().color($r('app.color.divider'));

            // 子任务
            Column({ space: 8 }) {
              Row() {
                Text('子任务')
                  .fontSize(13)
                  .fontColor($r('app.color.text_secondary'))
                  .layoutWeight(1);
                Text('+ 添加')
                  .fontSize(13)
                  .fontColor($r('app.color.accent'))
                  .onClick(() => {
                    if (this.newSubTaskText.trim()) {
                      this.parsed.subTasks.push(this.newSubTaskText.trim());
                      this.newSubTaskText = '';
                    }
                  });
              }
              .width('100%');

              if (this.parsed.subTasks.length > 0) {
                ForEach(this.parsed.subTasks, (item: string, index: number) => {
                  this.SubTaskRow(item, index);
                }, (item: string, index: number) => `${index}_${item}`);
              }

              TextInput({ placeholder: '输入新子任务...' })
                .fontSize(14)
                .placeholderColor($r('app.color.text_secondary'))
                .backgroundColor(Color.Transparent)
                .border({ width: 0 })
                .onChange((value: string) => {
                  this.newSubTaskText = value;
                });
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%');

            Divider().color($r('app.color.divider'));

            // 截止时间
            Row() {
              Text('截止时间')
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .width(80);
              Text(this.formatDateTime(this.parsed.deadline))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
                .onClick(() => {
                  // 弹出原生 TimePicker
                  this.showDateTimePicker(true);
                });
            }
            .width('100%');

            // 提醒时间
            Row() {
              Text('提醒时间')
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .width(80);
              Text(this.formatDateTime(this.parsed.reminder))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
                .onClick(() => {
                  this.showDateTimePicker(false);
                });
            }
            .width('100%');

            // 优先级
            Row({ space: 12 }) {
              Text('优先级')
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .width(80);
              ForEach([{ label: '普通', v: 0 }, { label: '重要', v: 1 }, { label: '紧急', v: 2 }], (item: { label: string, v: number }) => {
                Text(item.label)
                  .fontSize(13)
                  .fontColor(this.parsed.priority === item.v ? Color.White : $r('app.color.text_primary'))
                  .backgroundColor(this.parsed.priority === item.v ? $r('app.color.accent') : $r('app.color.bg_card'))
                  .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                  .borderRadius(16)
                  .onClick(() => {
                    this.parsed.priority = item.v;
                  });
              });
            }
            .width('100%');

            Blank();

            // 操作栏
            Row({ space: 12 }) {
              Button('重新输入')
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor($r('app.color.bg_card'))
                .height(48)
                .layoutWeight(1)
                .borderRadius(24)
                .onClick(() => this.handleReinput());

              Button('确认保存')
                .fontSize(15)
                .fontColor(Color.White)
                .backgroundColor($r('app.color.accent'))
                .height(48)
                .layoutWeight(1)
                .borderRadius(24)
                .onClick(() => this.handleConfirm());
            }
            .width('100%')
            .padding({ bottom: 8 });
          }
          .padding({ left: 24, right: 24, top: 16, bottom: 24 });
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off);
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_page'));
  }

  // ==========================================
  // 时间选择器 (调用鸿蒙原生 TimePicker/DatePicker)
  // ==========================================
  private showDateTimePicker(isDeadline: boolean) {
    // HarmonyOS NEXT 用 TimePickerDialog / DatePickerDialog
    // 这里只设默认选中当前时间, 完整 picker 弹窗写在下面
    TimePickerDialog.show({
      selected: new Date(this.parsed.deadline || Date.now()),
      onAccept: (value: TimePickerResult) => {
        const date = new Date(this.parsed.deadline || Date.now());
        date.setHours(value.hour, value.minute, 0, 0);
        if (isDeadline) {
          this.parsed.deadline = date.getTime();
        } else {
          this.parsed.reminder = date.getTime();
        }
      }
    });
  }
}
