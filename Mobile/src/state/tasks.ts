import { isWorkStep, type Event, type StepEvent, type TaskSummary } from '@/link/protocol';

import { appsOf } from './fold';

/** Newest first, as `tasks.list` orders them. */
export function sortTasks(tasks: readonly TaskSummary[]): TaskSummary[] {
  return tasks.slice().sort((a, b) => b.started_at - a.started_at);
}

/**
 * Keeps the list of work on the Mac current between `tasks.list` calls, from one live event:
 *
 * - A task's first step on the Mac adds it (titled by the message it answered, when this phone has it).
 * - Later steps count, and add their app.
 * - Its `task` event updates how it is going.
 *
 * Tasks that are only words, or only searched the web or remembered something, never show. `threadEvents` is the
 * thread after the event was applied; `isNew` says whether the event's id was new to it (a step sent again as it
 * changes is not another step). Returns the same array when nothing changed.
 */
export function applyToTasks(
  tasks: readonly TaskSummary[],
  change: { threadId: string; event: Event; isNew: boolean; threadEvents: readonly Event[] },
): readonly TaskSummary[] {
  const { threadId, event, isNew, threadEvents } = change;
  const taskId = event.task_id;
  if (!taskId || (event.kind !== 'step' && event.kind !== 'task')) return tasks;
  if (event.kind === 'step' && !isWorkStep(event)) return tasks;
  const index = tasks.findIndex((task) => task.task_id === taskId);

  if (event.kind === 'task') {
    if (index < 0) return tasks;
    const existing = tasks[index];
    if (
      existing.status === event.status &&
      existing.ended_at === event.ended_at &&
      existing.started_at === event.started_at
    ) {
      return tasks;
    }
    const next = tasks.slice();
    next[index] = { ...existing, status: event.status, started_at: event.started_at, ended_at: event.ended_at };
    return sortTasks(next);
  }

  // A step.
  if (index >= 0) {
    const existing = tasks[index];
    const app = event.app?.name;
    const addsApp = !!app && !existing.apps.includes(app);
    if (!isNew && !addsApp) return tasks;
    const next = tasks.slice();
    next[index] = {
      ...existing,
      step_count: existing.step_count + (isNew ? 1 : 0),
      apps: addsApp ? [...existing.apps, app] : existing.apps,
    };
    return next;
  }

  const steps = threadEvents.filter(
    (other): other is StepEvent => other.kind === 'step' && other.task_id === taskId && isWorkStep(other),
  );
  const taskEvent = threadEvents.find((other) => other.kind === 'task' && other.task_id === taskId);
  const asked = threadEvents.find((other) => other.kind === 'user' && other.task_id === taskId);
  const summary: TaskSummary = {
    task_id: taskId,
    thread_id: threadId,
    title: asked?.kind === 'user' ? asked.text : '',
    status: taskEvent?.kind === 'task' ? taskEvent.status : 'running',
    started_at: taskEvent?.kind === 'task' ? taskEvent.started_at : event.at,
    ended_at: taskEvent?.kind === 'task' ? taskEvent.ended_at : undefined,
    step_count: Math.max(1, steps.length),
    apps: appsOf(steps.length > 0 ? steps : [event]),
  };
  return sortTasks([summary, ...tasks]);
}
