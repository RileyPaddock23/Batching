# bench/batching

Fixtures, tools and results for the `PARALLEL` batching project. `NOTES.md` has the status, findings and design decisions; `SPENDING.md` logs every live model call.

All commands run from the repo root with the jac version pinned in `jac.toml`. Every `jac run` needs `--no-serve`; inside this project a plain `jac run` starts the dev server instead.

## Fixtures (`fixtures/`)

| Program | Kind | `PARALLEL` | Fan-out source | Data |
|---|---|---|---|---|
| `review_sentiment.agir` | positive | `label_reviews` | `reviews: list[str]` | `data/review_sentiment.json`: 50 reviews, gold labels |
| `field_extract.agir` | positive | `extract_emails` | `records: list[str]` | `data/field_extract.json`: 50 records, gold emails; 19 carry a company-address distractor |
| `neg_fixed_branch.agir` | negative | `gather_views` | literal `concurrency.spawn` list | none |
| `neg_tools.agir` | negative | `define_terms` | `terms: list[str]`, but the worker has an autonomy tool | none |

- **Inputs:** positive fixtures take their list through `run(task, model, "", params={"<input>": [...]})` and write their per-item outputs to `outputs.json` in the working directory.
- **Sizes:** list sizes 5/20/50 are the first N items of each data file.
- **Tags:** items carry unique `[r07]`/`[c07]` tags, which KeyedMock uses to answer each call.
- **Gate:** every fixture passes `./sigil gate <file>`.

## Tools (`tools/`)

```bash
# extract_concurrency over the cookbook, the examples and the fixtures (PDF Week 1)
jac run --no-serve bench/batching/tools/concurrency_report.jac > bench/batching/results/extract_concurrency.txt

# flag-off guard: batching OFF must lower every program byte-identically to chris
jac run --no-serve bench/batching/tools/golden.jac           # check (exit 1 on any mismatch)
jac test bench/batching/tools/golden.test.jac                # the same check as a test
jac run --no-serve bench/batching/tools/golden.jac -- --write   # re-record: ONLY on a chris checkout
jac run --no-serve bench/batching/tools/golden.jac -- --dump D   # write every lowered module to D/ (diff a lowering change)

# eval runner: dry run (KeyedMock, no model reachable) at 5/20/50 items
jac run --no-serve bench/batching/tools/run_eval.jac -- --sizes 5,20,50

# eval runner: LIVE (real calls on claude-cc/haiku). Refuses unless --max-calls covers
# the expected count it prints first. Log every live run in SPENDING.md.
jac run --no-serve bench/batching/tools/run_eval.jac -- --sizes 5 --live --calibrate --max-calls 11
```

- **`programs.jac`:** the shared program list (cookbook via `cookbook_files()`, `examples/*/*.agir`, fixtures).
- **`KeyedMock`** (`src/compiler/mechanical/scenarios/keyed_mock.jac`, shared with the src scenarios): a MockLLM whose reply is a function of the slot name and its real arguments. Under a `flow` fan-out, MockLLM's FIFO queue hands answers to whichever sibling asks first. It also logs every call's arguments (`calls.arg_log`).
- **`run_one.jac`:** one program at one size in one process (fresh working directory under `~/.cache/sigil-batching/runs`; lowered module under `~/.cache/sigil-batching/mods`, keyed by its hash).
- **`run_eval.jac`:** plans the runs, prints the expected call count and enforces `--max-calls` for live runs. It writes `<fixture>_n<N>_r<run>.json` per run plus `summary.json`.

**Metrics per run:**
- calls: total, by slot, and distinct inputs per slot;
- tokens: estimated in dry runs, recorded by `sigil_observe` in live runs; prompt tokens adjusted for the preamble with `--calibrate`;
- latency of `run()`, CPU count, `worker_errors`;
- per-item outputs, gold answers and correctness, and the nodes visited.

## Results (`results/`)

- `extract_concurrency.txt`: the report above.
- `dryrun/`: dry runs of both positive fixtures at 5/20/50 items. Dry accuracy is 1.0 by construction, and every worker receives its own item (distinct inputs = N). Before the Step 0c fix, the 20/50 runs showed only 17 distinct inputs (`NOTES.md` Finding 1).
