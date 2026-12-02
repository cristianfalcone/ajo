# Ajo bench

A lightweight port of [js-framework-benchmark](https://github.com/krausest/js-framework-benchmark)
(jsfb): the same nine keyed table operations, measured the way jsfb measures them (a Chrome trace
from the click to the paint commit, with jsfb's CPU throttling, warmups, sample counts, checks and
score weights), plus jsfb's memory and startup metrics. It runs Ajo from the working tree next to
ports of the jsfb implementations of a few reference libraries, so a change to `index.js` can be
measured against a stable baseline in minutes instead of through a full jsfb checkout.

It does not read, build or serve anything from a jsfb checkout. The subject ports and `main.css`
come from jsfb (Apache-2.0) and say so in their headers; Bootstrap 3.3.6 comes from npm.

## Setup

```sh
pnpm --dir bench install
```

The runner uses `playwright-core` and launches the system Chrome (`channel: 'chrome'`) by default.
Pick another browser with one of:

```sh
PLAYWRIGHT_EXECUTABLE=/path/to/chrome pnpm bench --ajo
PLAYWRIGHT_CHANNEL=msedge pnpm bench --ajo
PLAYWRIGHT_CHANNEL=bundled pnpm bench --ajo   # after pnpm --dir bench exec playwright-core install chromium
```

## Usage

`pnpm bench` from the repository root is the entry; flags pass through to `bench/run.mjs`, which
also runs directly with `node bench/run.mjs` from any directory.

| preset | subjects | CPU samples per operation | memory / first paint samples | use |
|---|---|---|---|---|
| (none) | ajo, vanilla, crank, inferno, solid, preact | jsfb's: 15, select 25 | 3 / 5 | full run, saved to `bench/results/` |
| `--quick` | same | 5 | 1 / 3 | a quick read of the whole set |
| `--ajo` | ajo, vanilla | 5 | 1 / 3 | the edit and measure loop |
| `--smoke` | same as full | 1 | 1 / 1 | checks that everything runs |

Without a preset, `--frameworks`, `--ops` or `--samples` make a custom run: it starts from the full
settings, prints `custom` and the overrides in its heading, and saves only with `--save`. Only a
full run with every subject valid and no failed sample writes `results/latest.md`.

| flag | effect |
|---|---|
| `--frameworks ajo,vanilla,react` | subjects to run (react is available but not in any preset) |
| `--ops create,select,memory` | operations: CPU ids (below), memory ids (`ready-memory`, `run-memory`, `update-memory`, `clear-memory`), startup ids (`size`, `brotli`, `paint`) or the groups `cpu`, `memory`, `startup` |
| `--samples 10` | CPU samples per operation, overriding the preset |
| `--save` | write results for a preset or custom run (full runs always write) |
| `--baseline <git ref>` | also measure Ajo at that ref as the subject `ajo@base`, in the same rounds, and test the difference (see below) |
| `--headed` | run Chrome headed, as jsfb does by default |
| `--traces` | keep every raw CPU trace under `bench/results/traces/` |
| `--port 7357` | port of the local server |

Before and after a renderer change, in one run:

```sh
# edit index.js
pnpm bench --ajo --baseline HEAD      # any git ref: a commit, a branch, a tag
```

`--baseline` extracts the repository at that ref (`git archive`) into `bench/.dist/base` and builds
the extra subject `ajo@base` from the same `subjects/ajo.jsx`, with `ajo` and `../../index.js`
resolved to the extracted sources, so only the library differs. Uncommitted edits are part of
`ajo` and never of `ajo@base`. It runs in every round next to the other subjects, and the report
adds one row per operation:

- `ajo / base`: the geometric mean of the per round ratios `ajo total / ajo@base total`, with its
  95% confidence interval.
- `p` and `verdict`: a paired t-test on the per round `log(ajo / ajo@base)`, `faster` or `slower`
  at p <= 0.05. Both totals of a pair come from the same round, seconds apart and in alternating
  order, so for identical code the pair's log ratio centers on 0 whatever load that round had,
  scaling or additive, and a load change between runs cannot produce a verdict. Additive load
  still pulls a real ratio toward 1, so a busy machine tends to understate the size of a change.
- `script ratio`: the median of the per round script ratios, as information: a renderer change
  shows there first, since it leaves out style, layout and paint.

Each operation is a separate test at 0.05 with no correction, so identical code gets about one
false verdict in two `--ajo --baseline` runs (9 tests). A real change repeats in a second run. A
run with `--baseline` never writes `latest.md`.

Timings depend on the machine and on its load, so read factors, ratios and the baseline verdicts,
not absolute milliseconds. Each run records the Chrome version and the load average at its start
and end. Numbers from two separate runs are not comparable at a verdict level: the load changes
between them, and dividing by vanilla does not remove that. The ratio to vanilla cancels only
load that scales every subject by the same factor; an added delay does not cancel (10 ms more on
both turns 20 / 10 = 2 into 30 / 20 = 1.5). Here the select ratio of identical Ajo code read 1.53,
1.61, 1.77, 2.08 and 2.00 across five runs, beyond its confidence interval within each run.

## What runs

### Subjects

| subject | source | why it is here |
|---|---|---|
| vanilla | jsfb `keyed/vanillajs` | the baseline; it is jsfb's code, so factors mean the same as in jsfb |
| ajo | `subjects/ajo.jsx`, importing `../../index.js` | the subject, written the documented way (README, LLMs.md) |
| crank | jsfb `keyed/crank` | the other generator component library: isolates the cost of the model |
| inferno | jsfb `keyed/inferno`, compiled with `babel-plugin-inferno` | the fastest mainstream keyed JSX diff; the ceiling for Ajo's architecture |
| solid | jsfb `keyed/solid`, compiled with `babel-preset-solid` | compiled fine-grained JSX, standing in for the signals family |
| preact | jsfb `keyed/preact-hooks` | small JSX VDOM with hooks, the closest positioning to Ajo |
| react (opt-in) | jsfb `keyed/react-hooks` | the well known reference, with scheduled commits |

Every subject renders the jsfb page into `#main` (jumbotron with `#run`, `#runlots`, `#add`,
`#update`, `#clear`, `#swaprows`, the `table.test-data` and the preload icon) and uses the shared
`data.js`, which generates labels and global ids exactly as jsfb does. All bundles come from one
esbuild config (ESM, minified, `chrome130`, production `NODE_ENV`), and every page is the same
shell with Bootstrap 3.3.6 and jsfb's `main.css`, served with cross origin isolation headers.

### CPU operations

The table is jsfb's `webdriver-ts/src/benchmarksPlaywright.ts`. Init runs untraced; the measured
run is one real click; the end check is polled until it holds.

| id (jsfb) | init | measured click | end check | slowdown | samples |
|---|---|---|---|---|---|
| create (01_run1k) | 5x create 1,000, clear | `#run` | row 1000 id is 6000 | 1x | 15 |
| replace (02_replace1k) | 5x create 1,000 | `#run` | row 1 id is 5001 | 1x | 15 |
| update (03_update10th1k_x16) | create 1,000, 3x update | `#update` | row 991 label ends with 4x ` !!!` | 4x | 15 |
| select (04_select1k) | create 1,000, select row 5 | row 2 label | row 2 has `danger` | 4x | 25 |
| swap (05_swap1k) | create 1,000, 6x swap | `#swaprows` | row 999 id is 2, row 2 id is 999 | 4x | 15 |
| remove (06_remove-one-1k) | create 1,000, remove rows 9, 8, 7, 6, 5, then 6 | row 4 remove icon | row 4 id is 10 | 2x | 15 |
| createMany (07_create10k) | 5x create 1,000, clear | `#runlots` | row 10000 label exists | 1x | 15 |
| append (08_create1k-after1k_x2) | 5x create 1,000, clear, create 1,000 | `#add` | row 2000 exists | 1x | 15 |
| clear (09_clear1k_x8) | 5x create 1,000, clear, create 1,000 | `#clear` | row 1000 is gone | 4x | 15 |

After the trace stops, each sample also checks the full post condition (row count, ids at the
checked positions, a single `danger` row); a failed sample is listed and not averaged.

### One CPU sample

1. A fresh page (Playwright gives each page its own context, so its own renderer), load, fonts ready.
2. The init steps, each click followed by its check. Clicks are real mouse input at the element's
   center; checks read `textContent` and classes, which never forces a layout.
3. CPU throttling for the operation, then tracing (`devtools.timeline`,
   `disabled-by-default-devtools.timeline`, `blink.user_timing`, as jsfb's Playwright runner), 50 ms, a forced major GC
   (`--js-flags=--expose-gc`), the click, polling the end check every 10 ms, 100 ms, stop.
4. The trace is reduced with a port of jsfb's `computeResultsCPU`, `computeResultsJS` and
   `computeResultsPaint` (`webdriver-ts/src/timeline.ts`), restricted to the renderer that received
   the click. The renderer runs the frame before the queued polling scripts, so the first poll
   lands after the commit and the harness stays out of the number. A trace without exactly one
   click, without a commit, or with a polling script (`EvaluateScript`) between the click and the
   commit is retried, up to three attempts, and then counts as a failed sample. Every rejected
   attempt is kept with its reason in the JSON (`retries` of the entry), and the report adds a
   plausibility line for each operation and subject that had one.

Operations run one at a time with one browser each; within an operation the samples go round
robin over the subjects, rotated by one each round, so load drift on a busy machine spreads over
every subject instead of favoring the ones that ran first. With `--baseline`, `ajo` and `ajo@base`
also alternate which of the two runs first.

### Correctness

Before any measurement, every subject gets an untimed check on a fresh page, a port of jsfb's
`isKeyed.ts` extended to every operation:

- `#add` on the empty table, then the exact markup of row 1000 (tags, classes, `aria-hidden`) and
  the static page markup (buttons, table classes, preload icon).
- With a MutationObserver: swap moves the two TRs and creates none, run replaces all 1,000 TRs,
  remove removes exactly the clicked TR.
- Node identity: update keeps every TR and changes only labels 0, 10, 20 and so on; select marks the
  clicked row, unmarks the previous one and keeps every TR; append keeps the existing TRs; remove
  keeps the others in order; clear leaves no rows; create 10,000 leaves 10,000.

A subject that fails is listed as invalid with the reason and left out of factors and scores.
Console errors and page errors fail the check or the sample.

## What the numbers mean

- **total** (the CPU table): milliseconds from the start of the click event dispatch to the end of
  the first paint `Commit` after the last script, timer, animation frame or layout that the click
  caused, as in jsfb. It includes the handler, microtasks, style, layout, paint and commit, but not
  the time the harness spends polling. Shown as `median (mean ± h), factor`: the median, then the
  mean with the half width `h` of its 95% confidence interval, with Student's t quantile
  (`t * sd / sqrt(n)`, t = 2.776 at 5 samples and 2.145 at 15); `-` below 2 samples. The interval
  belongs to the mean, so it is printed next to the mean; factors and scores use the median. jsfb
  prints the median ± that half width and uses the normal approximation (`1.959964 * sd /
  sqrt(n)`), which is about 30% too narrow at 5 samples.
- **n a/b**: a cell with only `a` of its `b` samples (the others failed). Such a cell gets no factor
  or ratio, and its operation is left out of every subject's score, as the report notes below the
  table.
- **factor**: the median divided by the smallest median among the valid subjects in this run, as
  jsfb computes it (jsfb's minimum is over all keyed frameworks in its result set, which is why
  vanilla is not always 1.00 there).
- **ratio to vanilla**: the median divided by vanilla's median in the same run; the reference that
  stays stable when the subject set changes. It is not a load correction between runs (see Usage).
- **weighted geometric mean**: jsfb's CPU score, the geometric mean of the factors with jsfb's
  per operation weights, over the operations every subject completed.
- **script / paint**: the time covered by top level script events (the click dispatch, function
  calls, timers, animation frames, microtasks) and by style, layout, pre-paint, paint, layerize and
  commit events inside the total, as the length of their union. They show where a difference
  comes from. The union is a sorted merge of the intervals; jsfb's `newContainedInterval` drops
  both of two identical intervals and counts partially overlapping ones twice. Events on the
  renderer main thread nest, so the two agree on real traces (0.00 ms apart on 75 traces checked).
- **memory**: `performance.measureUserAgentSpecificMemory()` in MB after a forced GC, for the page
  after load (jsfb 21), after creating 1,000 rows (22), after 5 updates of 1,000 rows (jsfb defines
  23 but has it disabled) and after 5 create and clear cycles (25).
- **startup**: the uncompressed and brotli sizes of the page shell plus the subject bundle (jsfb 41
  and 42; brotli applies to responses of 1 KiB or more, as jsfb's server does), and the
  `first-paint` time of a fresh page loading its bundle brotli compressed, as jsfb enables
  compression for 43. Each bundle is compressed once before anything is timed and served from
  memory, so every sample sees the same response; compressing on request put the compressor in the
  first sample of each subject (374 ms instead of about 61 for react). Memory and startup scores
  are unweighted geometric means of the factors; first paint enters the startup score only with at
  least 3 samples per subject, since one sample of it varied by 30% between runs here. The first
  paint session starts with one discarded load per subject: the first loads of a fresh browser
  pay its start-up work (round 0 read 69 to 97 ms against 36 to 60 for later rounds here).
- **plausibility**: layouts during select, more than one commit in the window, the rAF delay
  correction jsfb applies when a single animation frame waited longer than 16 ms, and rejected
  attempts that were retried (with their reasons).

## How this relates to js-framework-benchmark

Same as jsfb: the operations, their init steps, warmups, slowdowns and sample counts; the duration
rule; the forced GC before the click; real mouse clicks; the implementations of vanilla, crank,
inferno, solid, preact and react; Bootstrap 3.3.6 and `main.css`; the medians, factors and weights.
The trace categories are those of jsfb's Playwright runner; its Puppeteer runner, which this runner
otherwise follows, also records `disabled-by-default-v8.cpu_profiler`. No number here or in jsfb's
`timeline.ts` reads the profiler samples, so it is left out and its overhead with it.

Different, on purpose:

- Headless by default (`--headed` matches jsfb), and a 1280x800 viewport.
- Checks compare `textContent` exactly and add post conditions and node identity checks, where jsfb
  polls `innerText` with `includes`.
- Script and paint are restricted to the renderer process of the click; jsfb sums matching events
  from every process in the window.
- One shared esbuild config builds every subject; jsfb builds each one with its own rollup,
  webpack and terser settings, so sizes compare between subjects here and not with jsfb's table.
- The 95% interval uses Student's t instead of 1.96, and a cell short of samples gets no factor or
  score.
- jsfb's server brotli compresses every response of 1 KiB or more on each request
  (`server/app.ts`, `zlib.brotliCompressSync` in `onSend`), so its first paint includes the
  compressor; here each bundle is compressed once ahead of time, so first paint measures transfer,
  decompression, parse and render only. Only bundles are compressed, not the shared CSS.
- Pages wait for `load` and fonts instead of `networkidle`; memory uses a fresh context per sample
  instead of a fresh browser, with 3 samples at full instead of 1; first paint takes 3 samples in
  the quick presets and 5 at full instead of 1.
- Before and after is an in-run A/B (`--baseline`) with a paired t-test on per round log ratios;
  jsfb's compare mode runs a two sample t-test between two separate runs.
- Script and paint use a proper interval union instead of `newContainedInterval` (see above).
- First paint discards one load per subject before its samples.
- Samples go round robin over subjects; jsfb runs all samples of one framework back to back.
- Vanilla writes its static markup at module evaluation (jsfb keeps it in `index.html`), which only
  changes its first paint.
- The Ajo subject is the working tree, written with per-element handlers and a `Row` component;
  jsfb's `keyed/ajo` uses explicit event delegation and extra hand memoization.

Absolute milliseconds depend on the machine: jsfb's published tables come from a fast, idle
desktop. Factors and the order of subjects are the comparable part, and they carry noise from a
busy machine, which is what the confidence intervals and the baseline p values are for.

## Files

- `run.mjs`: the runner (build, serve, verify, measure, trace parsing, statistics, report).
- `data.js`: jsfb's row data (labels and global ids).
- `main.css`: jsfb's `css/main.css`.
- `subjects/`: one entry per subject.
- `results/` (ignored): `<date>.json` with every raw sample (with its round), flag, error and
  retried attempt, `<date>.md`, and `latest.md` for the last complete full run.
- `.dist/` (ignored): the bundles, and `base/` with the sources of `--baseline`.
