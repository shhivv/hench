import type {
  ApprovalEvent,
  AssistantEvent,
  Event,
  NoticeEvent,
  StepEvent,
  TaskEvent,
  TaskStatus,
  UserEvent,
} from '@/link/protocol';

/** A run of work: one task's steps, shown as a live card while it runs and as "12 steps · 41s" after. */
export type TaskBlock = {
  type: 'task';
  key: string;
  taskId: string;
  task?: TaskEvent;
  steps: StepEvent[];
  state: TaskStatus;
  stepCount: number;
  failedCount: number;
  /** Known once the task ended. */
  durationMs?: number;
  startedAt?: number;
};

export type ThreadItem =
  | { type: 'user'; key: string; event: UserEvent }
  | { type: 'assistant'; key: string; event: AssistantEvent }
  | { type: 'approval'; key: string; event: ApprovalEvent }
  | { type: 'notice'; key: string; event: NoticeEvent }
  | TaskBlock;

/**
 * Turns a thread's events into what the thread screen shows, in order. Steps and the task event of one task fold into
 * a single block, placed where that task's first step happened, so the planner's opening words read before it. A
 * running task with no steps yet sits at the end; a finished one with no steps shows only if it failed or stopped
 * (where its task event was). Messages, approvals and notices stay where they happened.
 */
export function foldThread(events: readonly Event[]): ThreadItem[] {
  const items: ThreadItem[] = [];
  const blocks = new Map<string, TaskBlock>();
  const placed = new Set<string>();
  /** Where each task's event appeared, for blocks that never get a step. */
  const taskEventIndex = new Map<string, number>();

  const blockFor = (taskId: string, at: number): TaskBlock => {
    let block = blocks.get(taskId);
    if (!block) {
      block = {
        type: 'task',
        key: `task:${taskId}`,
        taskId,
        steps: [],
        state: 'running',
        stepCount: 0,
        failedCount: 0,
        startedAt: at,
      };
      blocks.set(taskId, block);
    }
    return block;
  };

  for (const event of events) {
    switch (event.kind) {
      case 'user':
        items.push({ type: 'user', key: event.id, event });
        break;
      case 'assistant':
        items.push({ type: 'assistant', key: event.id, event });
        break;
      case 'approval':
        items.push({ type: 'approval', key: event.id, event });
        break;
      case 'notice':
        items.push({ type: 'notice', key: event.id, event });
        break;
      case 'step': {
        const taskId = event.task_id ?? `step:${event.id}`;
        const block = blockFor(taskId, event.at);
        block.steps.push(event);
        if (!placed.has(taskId)) {
          placed.add(taskId);
          items.push(block);
        }
        break;
      }
      case 'task': {
        const taskId = event.task_id ?? event.id;
        const block = blockFor(taskId, event.started_at);
        block.task = event;
        if (!taskEventIndex.has(taskId)) taskEventIndex.set(taskId, items.length);
        break;
      }
    }
  }

  for (const block of blocks.values()) finishBlock(block);

  // Blocks without steps.
  const late: { index: number; block: TaskBlock }[] = [];
  for (const block of blocks.values()) {
    if (placed.has(block.taskId)) continue;
    if (block.state === 'running') late.push({ index: Infinity, block });
    else if (block.state !== 'done') late.push({ index: taskEventIndex.get(block.taskId) ?? items.length, block });
  }
  late
    .sort((a, b) => b.index - a.index)
    .forEach(({ index, block }) => items.splice(Number.isFinite(index) ? index : items.length, 0, block));
  return items;
}

function finishBlock(block: TaskBlock) {
  const { task, steps } = block;
  block.stepCount = steps.length;
  block.failedCount = steps.filter((step) => step.status === 'failed').length;
  if (task) {
    block.state = task.status;
    block.startedAt = task.started_at;
    if (task.ended_at != null) block.durationMs = Math.max(0, task.ended_at - task.started_at);
  } else {
    // No task event yet (or it was never sent): running while any step runs.
    block.state = steps.some((step) => step.status === 'running') ? 'running' : 'done';
    if (block.state !== 'running' && steps.length > 0) {
      const last = steps[steps.length - 1];
      block.durationMs = Math.max(0, last.at + (last.elapsed_ms ?? 0) - steps[0].at);
    }
  }
}

/**
 * A finished task's headline: how it ended and where ("Done in Mail and Safari"). The planner's own words, which the Mac
 * also sends as the task's summary, are already in the thread right below, so they are not repeated here.
 */
export function outcomeTitle(block: Pick<TaskBlock, 'state' | 'steps'>): string {
  const apps: string[] = [];
  for (const step of block.steps) {
    const name = step.app?.name;
    if (name && !apps.includes(name)) apps.push(name);
  }
  const where =
    apps.length === 0
      ? ''
      : apps.length === 1
        ? ` in ${apps[0]}`
        : apps.length === 2
          ? ` in ${apps[0]} and ${apps[1]}`
          : ` in ${apps[0]}, ${apps[1]} and ${apps.length - 2 === 1 ? 'one more app' : `${apps.length - 2} more apps`}`;
  switch (block.state) {
    case 'done':
      return `Done${where}`;
    case 'failed':
      return `Couldn’t finish${where}`;
    case 'stopped':
      return 'Stopped';
    default:
      return `Working${where}`;
  }
}

/** "12 steps · 41s" */
export function summaryLabel(block: Pick<TaskBlock, 'stepCount' | 'durationMs'>): string {
  const steps = `${block.stepCount} ${block.stepCount === 1 ? 'step' : 'steps'}`;
  return block.durationMs == null ? steps : `${steps} · ${formatDuration(block.durationMs)}`;
}

/** "41s", "2m 5s", "1h 4m". */
export function formatDuration(ms: number): string {
  const seconds = Math.max(0, Math.round(ms / 1000));
  if (seconds < 60) return `${seconds}s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) {
    const rest = seconds % 60;
    return rest ? `${minutes}m ${rest}s` : `${minutes}m`;
  }
  const hours = Math.floor(minutes / 60);
  const restMinutes = minutes % 60;
  return restMinutes ? `${hours}h ${restMinutes}m` : `${hours}h`;
}

/** "0:07", "12:30": a running clock. */
export function formatClock(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  const minutes = Math.floor(seconds / 60);
  return `${minutes}:${String(seconds % 60).padStart(2, '0')}`;
}

/** The task that is still running in a thread, if any. */
export function runningTask(items: readonly ThreadItem[]): TaskBlock | undefined {
  for (let index = items.length - 1; index >= 0; index -= 1) {
    const item = items[index];
    if (item.type === 'task' && item.state === 'running') return item;
  }
  return undefined;
}
