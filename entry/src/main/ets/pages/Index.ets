// ==========================================
// Index.ets — 首页布局
// Stack 容器 + Hero + 任务列表 + 左滑删除 + FAB
// ==========================================

import { TaskItem, TaskStatus } from './TaskModel';
import { InputSheetComponent } from './InputSheetComponent';

@Entry
@Component
struct Index {
  // ==========================================
  // 全局状态
  // ==========================================
  @State taskList: TaskItem[] = [
    // 示例数据 (生产从持久化存储加载)
    new TaskItem({
      title: '提交月度报告',
      subTasks: ['整理本月数据', '撰写正文', '校对排版'],
      deadline: Date.now() + 1000 * 60 * 90,  // 1.5 小时后
      reminder: Date.now() + 1000 * 60 * 75,
      priority: 2,
      status: TaskStatus.TODO
    }),
    new TaskItem({
      title: '回复客户邮件',
      subTasks: [],
      deadline: Date.now() + 1000 * 60 * 60 * 5,
      priority: 1,
      status: TaskStatus.TODO
    }),
    new TaskItem({
      title: '买牛奶',
      subTasks: [],
      priority: 0,
      status: TaskStatus.TODO
    })
  ];

  // 半模态显示控制
  @State isSheetShow: boolean = false;

  // ==========================================
  // 业务逻辑
  // ==========================================

  // 计算 Hero 文本 (情绪化提示)
  private computeHeroText(): string {
    const todos = this.taskList.filter(t => !t.isDone());
    const dones = this.taskList.filter(t => t.isDone());

    // 全部完成 → 绿色鼓励
    if (this.taskList.length > 0 && todos.length === 0) {
      return '今日事今日毕，去喝杯咖啡吧 ☕';
    }

    // 紧急 (< 2h 截止)
    for (const t of todos) {
      const hours = t.hoursToDeadline();
      if (hours !== null && hours <= 2 && hours >= 0) {
        return `⚠️ 距【${t.title}】截止仅剩 ${hours} 小时`;
      }
      // 已过期
      if (t.hoursToDeadline() !== null && t.hoursToDeadline() < 0) {
        return `【${t.title}】已逾期，请尽快处理`;
      }
    }

    // 重要任务统计
    const important = todos.filter(t => t.priority >= 1).length;
    if (important > 0) {
      return `今天有 ${important} 个重要任务待办`;
    }

    // 普通统计
    if (todos.length > 0) {
      return `今天有 ${todos.length} 件小事要做`;
    }

    return '把大脑清空，今天交给 SmartTask';
  }

  // Hero 颜色 (情绪化)
  private computeHeroColor(): string {
    const todos = this.taskList.filter(t => !t.isDone());
    if (this.taskList.length > 0 && todos.length === 0) {
      return '#10B981'; // 绿
    }
    for (const t of todos) {
      const h = t.hoursToDeadline();
      if (h !== null && h <= 2) return '#EF4444'; // 红
    }
    return '#1F2937'; // 深灰
  }

  // 切换完成状态
  private toggleTask(id: string) {
    const target = this.taskList.find(t => t.id === id);
    if (target) {
      target.status = target.isDone() ? TaskStatus.TODO : TaskStatus.DONE;
    }
  }

  // 删除
  private deleteTask(id: string) {
    const idx = this.taskList.findIndex(t => t.id === id);
    if (idx >= 0) {
      this.taskList.splice(idx, 1);
    }
  }

  // 接收半模态确认回调
  private addTask(task: TaskItem) {
    this.taskList.unshift(task);
    this.isSheetShow = false;
  }

  // 格式化时间标签
  private formatTimeShort(ts: number | null): string {
    if (ts === null) return '';
    const d = new Date(ts);
    const pad = (n: number) => n < 10 ? `0${n}` : `${n}`;
    const today = new Date();
    if (d.getDate() === today.getDate() && d.getMonth() === today.getMonth()) {
      return `今天 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
    }
    return `${d.getMonth() + 1}/${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  // ==========================================
  // 子组件: 删除按钮 (左滑 reveal)
  // ==========================================
  @Builder
  deleteBuilder(id: string) {
    Button('删除')
      .fontSize(15)
      .fontColor(Color.White)
      .backgroundColor('#EF4444')
      .width(96)
      .height('100%')
      .borderRadius(0)
      .onClick(() => this.deleteTask(id));
  }

  // ==========================================
  // 子组件: 任务行
  // ==========================================
  @Builder
  TaskRow(task: TaskItem) {
    Row({ space: 12 }) {
      // 复选框
      Checkbox()
        .select(task.isDone())
        .selectedColor($r('app.color.accent'))
        .width(22)
        .height(22)
        .onChange(() => this.toggleTask(task.id));

      // 内容
      Column({ space: 6 }) {
        Text(task.title)
          .fontSize(16)
          .fontColor(task.isDone() ? $r('app.color.text_secondary') : $r('app.color.text_primary'))
          .decoration({ type: task.isDone() ? TextDecorationType.LineThrough : TextDecorationType.None });

        Row({ space: 8 }) {
          // 优先级标签
          if (task.priority === 2) {
            Text('紧急')
              .fontSize(11)
              .fontColor('#EF4444')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
              .border({ width: 1, color: '#EF4444' });
          } else if (task.priority === 1) {
            Text('重要')
              .fontSize(11)
              .fontColor('#F59E0B')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
              .border({ width: 1, color: '#F59E0B' });
          }

          // 时间标签
          if (task.deadline) {
            Text(this.formatTimeShort(task.deadline))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'));
          }

          // 子任务数
          if (task.subTasks.length > 0) {
            Text(`${task.subTasks.length} 子项`)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'));
          }
        };
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 });
  }

  // ==========================================
  // 子组件: 零状态视图
  // ==========================================
  @Builder
  EmptyState() {
    Column({ space: 24 }) {
      Blank();
      Text('☕')
        .fontSize(64);
      Text('今天是完美的一天，把大脑清空')
        .fontSize(18)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.Center);
      Text('交给我吧')
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'));
      Blank();
      // 箭头指向下方 FAB
      Text('↓')
        .fontSize(28)
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: 96 });
    }
    .width('100%')
    .layoutWeight(1);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        // ==========================================
        // Hero 顶部高亮区
        // ==========================================
        Column({ space: 8 }) {
          Text(this.computeHeroText())
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.computeHeroColor())
            .maxLines(2)
            .textAlign(TextAlign.Start)
            .width('100%');

          Text(`${new Date().getMonth() + 1}月${new Date().getDate()}日 · ${this.taskList.filter(t => !t.isDone()).length} 项待办`)
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .width('100%');
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 48, bottom: 24 });

        // ==========================================
        // 任务列表 OR 零状态
        // ==========================================
        if (this.taskList.length === 0) {
          this.EmptyState();
        } else {
          List({ space: 1 }) {
            ForEach(this.taskList, (task: TaskItem) => {
              ListItem() {
                this.TaskRow(task);
              }
              .swipeAction({ end: this.deleteBuilder(task.id) })
              .backgroundColor($r('app.color.bg_card'));
            }, (task: TaskItem) => task.id);
          }
          .width('100%')
          .layoutWeight(1)
          .listDirection(Axis.Vertical)
          .divider({ strokeWidth: 1, color: $r('app.color.divider') })
          .padding({ left: 16, right: 16, top: 8, bottom: 96 });
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_page'));

      // ==========================================
      // 底部悬浮按钮 (FAB)
      // ==========================================
      Button() {
        Text('+')
          .fontSize(28)
          .fontColor(Color.White)
          .fontWeight(FontWeight.Light);
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .backgroundColor($r('app.color.accent'))
      .margin({ bottom: 32 })
      .shadow({ radius: 12, color: '#40000000', offsetY: 4 })
      .onClick(() => {
        this.isSheetShow = true;
      });

      // ==========================================
      // 半模态弹窗 (bindSheet)
      // ==========================================
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.isSheetShow, this.InputSheetBuilder(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      showClose: false,
      onDisappear: () => {
        this.isSheetShow = false;
      }
    });
  }

  // ==========================================
  // 半模态内容 builder
  // ==========================================
  @Builder
  InputSheetBuilder() {
    InputSheetComponent({
      onConfirm: (task: TaskItem) => this.addTask(task)
    });
  }
}
