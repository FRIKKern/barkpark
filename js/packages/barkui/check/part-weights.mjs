// Each part's weight in the job split (check/jobs.mjs, split, and startOrder): its seconds on CI's hosted runner, as
// one run's check jobs printed them ("time: <s> s of its … limit"), all from the one run named here. The split deals
// the heaviest parts out first, one to each group before any group takes a second (docs/PARTS.md says the rule). A
// part with no reading here (a new part, a proof copy) weighs the median reading, as a typical part does, so it never
// ties the heaviest and the heaviest readings still go one to a group. Nothing writes a reading: the plan job names
// each part folder with none (`node check/jobs.mjs --matrix`, on its log), and its reading is written here by hand
// from a hosted run's time: line. A test holds that every name here is a part folder.
export const PART_READINGS = {
  run: 53171237660,
  commit: 'd9322fe53e',
  jobs: [164653744368, 164653744309, 164653744418, 164653744331, 164653744342, 164653744323],
  seconds: {
    autocomplete: 181.7,
    button: 302.7,
    checkbox: 183.5,
    combobox: 272.5,
    command: 131.0,
    dialog: 180.6,
    'empty-state': 166.0,
    'list-row': 171.6,
    menu: 185.9,
    menubar: 261.7,
    'message-box': 182.4,
    'number-input': 162.8,
    'password-input': 344.9,
    popover: 238.5,
    radio: 214.7,
    'segmented-control': 177.2,
    select: 317.8,
    slider: 126.1,
    'status-badge': 112.9,
    switch: 214.9,
    tabs: 195.2,
    'text-field': 198.3,
    textarea: 305.0,
    toggle: 129.0,
    toolbar: 198.3,
    tooltip: 244.6,
    'trigger-menu': 160.2,
  },
}

/** The middle of a list of numbers (the mean of the two middle ones for an even count); 0 for none. */
const median = (xs) => {
  if (!xs.length) return 0
  const s = [...xs].sort((a, b) => a - b)
  const m = Math.floor(s.length / 2)
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2
}

/** A part's weight: its reading in `readings`, or the median reading there when it has none. */
export const weightOf = (name, readings = PART_READINGS.seconds) => readings[name] ?? median(Object.values(readings))

/** The names among `names` that have no reading. */
export const unreadOf = (names, readings = PART_READINGS.seconds) => names.filter((n) => !Object.hasOwn(readings, n))

/** The readings that name no folder among `folders`. */
export const staleOf = (folders, readings = PART_READINGS.seconds) => Object.keys(readings).filter((n) => !folders.includes(n))
