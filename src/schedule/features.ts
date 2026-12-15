// A UI rollback never restores dates suppressed by the server.
export const features = {
  dates: import.meta.env.VITE_SCHEDULE_DATES !== 'false',
  events: import.meta.env.VITE_SCHEDULE_EVENTS !== 'false',
  search: import.meta.env.VITE_SCHEDULE_SEARCH !== 'false',
  calendar: import.meta.env.VITE_SCHEDULE_CALENDAR !== 'false',
} as const
