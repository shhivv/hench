import type { CardEvent, Event } from '@/link/protocol';
import { foldThread } from '@/state/fold';

import { dayAndMonth } from '../cards/dates';

const T0 = 1_700_000_000_000;

const flight: CardEvent = {
  id: 'T1-card-c1',
  seq: 3,
  at: T0 + 3,
  task_id: 'T1',
  kind: 'card',
  card: {
    kind: 'flight',
    number: 'BA 117',
    airline: 'British Airways',
    status: 'on time',
    from: { code: 'LHR', city: 'London', time: '9:40 AM' },
    to: { code: 'JFK', city: 'New York', time: '12:35 PM' },
  },
  text: 'British Airways BA 117 London (LHR) → New York (JFK). On time.',
};

describe('cards', () => {
  it('shows a card where Hench showed it, before its reply, with the typing dots after it', () => {
    const events: Event[] = [
      { id: 'u1', seq: 1, at: T0 + 1, kind: 'user', text: 'Is my flight on time?', task_id: 'T1' },
      { id: 'task-T1', seq: 2, at: T0 + 2, task_id: 'T1', kind: 'task', status: 'running', started_at: T0 },
      flight,
    ];
    const items = foldThread(events);
    const kinds = items.map((item) => item.type).filter((type) => type !== 'time');
    expect(kinds).toEqual(['mine', 'card', 'typing']);

    const answered = foldThread([
      ...events.slice(0, 1),
      { ...events[1], status: 'done', ended_at: T0 + 5 } as Event,
      flight,
      { id: 'a1', seq: 4, at: T0 + 4, task_id: 'T1', kind: 'assistant', text: 'Leave by 7.', streaming: false },
    ]);
    expect(answered.map((item) => item.type).filter((type) => type !== 'time')).toEqual(['mine', 'card', 'aero']);
  });

  it('reads the day and month for an event’s calendar tile, however the date is written', () => {
    expect(dayAndMonth('Sat 6 Dec')).toEqual({ day: '6', month: 'DEC' });
    expect(dayAndMonth('December 21st, 2026')).toEqual({ day: '21', month: 'DEC' });
    expect(dayAndMonth('Tomorrow')).toBeNull();
  });
});
