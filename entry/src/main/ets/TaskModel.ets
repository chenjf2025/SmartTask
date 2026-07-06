// ==========================================
// TaskModel.ets — 统一数据模型
// 严格使用 @Observed + @ObjectLink 链路响应式更新
// ==========================================

import util from '@ohos.util.util';

// 任务状态枚举
export enum TaskStatus {
  TODO = 0,
  DONE = 1
}

// 任务核心实体
@Observed
export class TaskItem {
  id: string = util.generateRandomUUID(true);
  title: string = '';
  subTasks: string[] = [];          // AI 解析出的子步骤
  deadline: number | null = null;   // 截止时间戳 (ms)
  reminder: number | null = null;   // 提醒时间戳 (ms)
  priority: number = 0;             // 0:普通, 1:重要, 2:紧急
  status: TaskStatus = TaskStatus.TODO;

  constructor(init?: Partial<TaskItem>) {
    Object.assign(this, init);
  }

  // 是否已完成
  isDone(): boolean {
    return this.status === TaskStatus.DONE;
  }

  // 是否过期 (用于 Hero 警示)
  isOverdue(): boolean {
    if (this.deadline === null || this.isDone()) return false;
    return Date.now() > this.deadline;
  }

  // 距截止小时数 (用于 Hero 警示)
  hoursToDeadline(): number | null {
    if (this.deadline === null) return null;
    const diff = this.deadline - Date.now();
    return Math.round((diff / (1000 * 60 * 60)) * 10) / 10; // 保留 1 位小数
  }
}

// AI 解析结果 (Confirm 阶段展示)
@Observed
export class ParsedTask {
  title: string = '';
  subTasks: string[] = [];
  deadline: number | null = null;
  reminder: number | null = null;
  priority: number = 0;

  constructor(init?: Partial<ParsedTask>) {
    Object.assign(this, init);
  }
}
