// Each part's weight in the job split (check/jobs.mjs, split, and startOrder): its seconds on CI's hosted runner, as
// one run's check jobs printed them ("time: <s> s of its … limit"), all from the one run named here. The split deals
// the heaviest parts out first, one to each group before any group takes a second (docs/PARTS.md says the rule). A
// part with no reading here (a new part, a proof copy) weighs the median reading, as a typical part does, so it never
// ties the heaviest and the heaviest readings still go one to a group. Nothing writes a reading: the plan job names
// each part folder with none (`node check/jobs.mjs --matrix`, on its log), and its reading is written here by hand
// from a hosted run's time: line. A test holds that every name here is a part folder.
export const PART_READINGS = {
  run: 52509297050,
  commit: '6b766dd28d',
  jobs: [162450901758, 162450901715, 162450901735, 162450901784, 162450901999],
  seconds: {
    autocomplete: 128.0,
    button: 276.4,
    checkbox: 193.8,
    combobox: 170.4,
    command: 153.6,
    dialog: 215.2,
    menu: 154.1,
    menubar: 208.9,
    'number-input': 154.7,
    'password-input': 320.9,
    popover: 230.6,
    radio: 281.1,
    'segmented-control': 132.9,
    select: 294.2,
    slider: 136.4,
    switch: 131.3,
    tabs: 119.8,
    'text-field': 138.9,
    textarea: 173.7,
    toggle: 133.7,
    toolbar: 218.3,
    tooltip: 226.7,
    'trigger-menu': 203.3,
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
