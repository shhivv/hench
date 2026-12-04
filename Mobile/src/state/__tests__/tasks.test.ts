import type { Event, StepEvent, TaskSummary } from '@/link/protocol';

import { applyEvent } from '../events';
import { applyToTasks } from '../tasks';

const step = (id: string, seq: number, app: string, status: StepEvent['status'] = 'running'): StepEvent => ({
  id,
  seq,
  at: 1000 + seq,
  task_id: 'T1',
  kind: 'step',
  tool: 'click',
  title: id,
  app: { name: app },
  status,
});

/** Applies events one by one, as the controller does, and returns the tasks list after each. */
function play(events: Event[], start: readonly TaskSummary[] = []) {
  let threadEvents: readonly Event[] = [];
  let tasks = start;
  const history: (readonly TaskSummary[])[] = [];
  for (const event of events) {
    const isNew = !threadEvents.some((existing) => existing.id === event.id);
    threadEvents = applyEvent(threadEvents, event);
    tasks = applyToTasks(tasks, { threadId: 'main', event, isNew, threadEvents });
    history.push(tasks);
  }
  return { tasks, history };
}

describe('applyToTasks', () => {
  const asked: Event = { id: 'u1', seq: 1, at: 1000, kind: 'user', text: 'Email Sam', task_id: 'T1' };
  const running: Event = { id: 'tk', seq: 2, at: 1001, kind: 'task', task_id: 'T1', status: 'running', started_at: 1001 };

  it('leaves out a task whose only steps are quiet ones (a timer on the iPhone, the weather)', () => {
    const timer: StepEvent = { ...step('q1', 3, 'Hench'), tool: 'iphone_timer' };
    const weather: StepEvent = { ...step('q2', 4, 'Hench'), tool: 'weather' };
    const { history } = play([asked, running, timer, weather]);
    expect(history.every((tasks) => tasks.length === 0)).toBe(true);
  });

  it('leaves out a task that is only words', () => {
    const words: Event = { id: 'a1', seq: 3, at: 1002, kind: 'assistant', task_id: 'T1', text: 'Hi!', streaming: false };
    const done: Event = { ...running, seq: 4, status: 'done', ended_at: 1500 } as Event;
    const { history } = play([asked, running, words, done]);
    expect(history.every((tasks) => tasks.length === 0)).toBe(true);
  });

  it('adds a task at its first step, titled by the message it answered, and counts later steps and apps', () => {
    const { tasks, history } = play([
      asked,
      running,
      step('s1', 3, 'Mail'),
      step('s1', 4, 'Mail', 'done'),
      step('s2', 5, 'Safari'),
    ]);
    expect(history[1]).toEqual([]);
    expect(history[2]).toEqual([
      {
        task_id: 'T1',
        thread_id: 'main',
        title: 'Email Sam',
        status: 'running',
        started_at: 1001,
        ended_at: undefined,
        step_count: 1,
        apps: ['Mail'],
      },
    ]);
    // The same step sent again isn't another step.
    expect(history[3]).toBe(history[2]);
    expect(tasks[0]).toMatchObject({ step_count: 2, apps: ['Mail', 'Safari'] });
  });

  it('leaves out web searches: they aren’t work on the Mac', () => {
    const search: Event = { ...step('w1', 3, 'Safari'), tool: 'web_search', app: undefined };
    const { tasks } = play([asked, running, search]);
    expect(tasks).toEqual([]);
    const { tasks: mixed } = play([asked, running, search, step('s1', 4, 'Mail')]);
    expect(mixed[0]).toMatchObject({ step_count: 1, apps: ['Mail'] });
  });

  it('follows the task’s status to its end', () => {
    const { tasks } = play([
      asked,
      running,
      step('s1', 3, 'Mail'),
      { ...running, seq: 4, status: 'done', ended_at: 9000 } as Event,
    ]);
    expect(tasks[0]).toMatchObject({ status: 'done', ended_at: 9000 });
  });

  it('keeps newest first', () => {
    const older: TaskSummary = {
      task_id: 'T0',
      thread_id: 'main',
      title: 'Earlier',
      status: 'done',
      started_at: 10,
      step_count: 2,
      apps: ['Finder'],
    };
    const { tasks } = play([asked, running, step('s1', 3, 'Mail')], [older]);
    expect(tasks.map((task) => task.task_id)).toEqual(['T1', 'T0']);
  });
});
