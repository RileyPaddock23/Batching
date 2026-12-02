# Batching LLM calls in AG-IR loops: report

> **Status: live sweep done (2026-12-01).**
> - **Sources:** the numbers below come from `results/sweep-live/`:
>   - `summary.md`: means per cell;
>   - `analysis.md`: relative costs, item kinds, fallbacks, every wrong output;
>   - the two figures.
> - **Still open:** the course's frozen program set (§3); only the two development fixtures were swept.

## 1. Summary
The pass packs the independent per-item LLM calls of a list-driven `PARALLEL` into batched calls of K items. It validates every batched answer and re-runs only the failed items through the original per-item worker.

On two synthetic fixtures, at 5/20/50 items with 5 runs per cell on claude-cc/haiku (1,620 live calls):
- **Calls:** batching cut calls from 50 per run to 25–27 at K = 2, 15–18 at K = 4, 9–15 at K = 8 and 1 at K = all, fallbacks included.
- **Prompt tokens:** at 50 items, with the fixed per-call overhead subtracted, prompt tokens changed by +1% to +11% at K = 2 and fell 21–29% at K = 4, 34–45% at K = 8 and 65–68% at K = all.
- **Completion tokens:** they grew 3–11×.
- **Latency:** wall-clock latency did not improve (−2% to +50% at 50 items), because the per-item calls already run 16 at a time.

Validation caught 151 bad items, almost all empty results, and re-ran the 150 that needed it with no failures. Accuracy held at 1.0 at K = 1 (750 items) and at K = 2–8 for sentiment. Field extraction lost up to 4 items in a few 50-item runs, plus one 5-item chunk that came back without answers.

The main accuracy risk is a failure mode validation cannot see. A batched call sometimes returns a description of the work for every item ("Classified sentiment; output returned inline.") instead of the answers. This is why accuracy falls at **K = all for review_sentiment** (2 of 5 runs scored 0 at 50 items). Under the summary rule, **field_extract falls at K = 2**, on 3 wrong items in 250.

## 2. Method
A compiler pass in SIGIL's mechanical back-end (LOWER) that batches the independent per-item LLM calls of a list-driven `PARALLEL`.

1. **Detection** (`src/compiler/mechanical/concurrency.jac`: `batch_candidates`, `annotate_batch`). A `PARALLEL` is a candidate when:
   - its fan-out source is a list-typed read carry, resolved by the lowering's own rule;
   - its worker has no autonomy tools;
   - G6_PAR reports no false parallelism on it;
   - its write carry has an exact batched join (text, list, `any` or none);
   - its generated names don't collide.

   The decision is recorded on the instruction as `batch:` (AIS §12.2: other implementations ignore it). It is reported as an advisory `G6_PAR-BATCH` line and never as a finding.
2. **Batched slot** (`batching.jac`: `emit_batch_slot`). `<node>_batch_worker(items: list[<X>BatchItem]) -> list[<X>BatchResult]`, where each item and result carries an integer `id`.
   - Its `sem` is the node's `doc` plus the batching rules.
   - Its output budget is `min(K × (per_item + 24) + 64, cap)`, evaluated per call.
   - It gets one attempt (`max_output_retries=0`).
3. **Lowering** (`emit_batch_fanout`, `emit_batch_sib`). The list is split into chunks of K, and the batched slot is called once per chunk, concurrently (`flow`/`wait` through a launcher function; chunks cross `flow` as JSON strings). The results are put back in item order by id, and the carry is written with the same join as the per-item path. K = 1 runs the original per-item path.
4. **Validation and fallback** (`_batch_validate`, `_batch_merge`). An item is valid only if exactly one result carries its id and that result is non-empty.
   - Per-item failures are `missing`, `duplicate` and `ill_typed`; `unknown_id` is logged only.
   - Whole-chunk failures are `call_error`, `truncated` and `parse_error`.
   - Only the failed items are re-run through the original per-item worker, after the batch phase. Every fallback is logged (`SIGIL_BATCH_LOG`).
5. **Switches.** `SIGIL_BATCH=1` (compile time). `SIGIL_BATCH_K=<n>|all`, `SIGIL_BATCH_LOG` and `SIGIL_BATCH_MAX_TOKENS` (run time). With `SIGIL_BATCH` unset, the lowering is byte-identical to the unbatched compiler (`bench/batching/golden/`).

Also found and fixed on the way (Step 0c): the existing `PARALLEL` fan-out handed most siblings the **last** item once the list was longer than the thread pool (50 items → 17 distinct worker inputs). Without the fix, the K = 1 baseline at 20/50 items would have been wrong.

## 3. Setup
- **Programs.**
  - Development fixtures: `review_sentiment` (label sentiment), `field_extract` (extract the customer's email; 19 of 50 records also contain a company address as a distractor).
  - Course programs with a list-driven `PARALLEL`: **not swept**. The frozen set's path is still unknown; the sweep takes any directory (`sweep.jac -- --programs <dir> --data-dir <dir>`).
- **Data.** 50 hand-written synthetic items per fixture, with gold answers. Sizes 5/20/50 are prefixes.
- **Model.** `claude-cc/haiku` on Claude Max (20x plan, extra usage off) through Claude Code 2.1.333.
  - **How a call is made:** `claude -p --model haiku` with a one-turn `sigil-slot` agent persona that replaces Claude Code's default system prompt. The resolved model id is not recorded.
  - **Fixed per-call overhead:** 677 tokens, served from cache (measured with `--calibrate`).
  - **Ignored settings:** the route ignores `max_tokens` and `response_format`, so the result schema reaches the model only through the prompt.
- **Grid.** K ∈ {1 (baseline), 2, 4, 8, all} × sizes {5, 20, 50} × 5 runs per cell: 150 runs.
  - At 5 items, K = 8 and K = all are the same configuration (one chunk of 5).
- **Concurrency.** Per-item siblings and batched chunks both run on jac's thread pool of 16 (12 CPUs).
- **Machine and date.** 12 CPUs; jac 0.40.2; Python 3.14; plots with the system python3 and matplotlib 3.10.7. Run on 2026-12-01, 22:50–23:19 EST.
- **Command.** `jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live`. The first 2 cells ran first as a check, and the sweep resumed from them; see `SPENDING.md`.

## 4. Metrics
| metric | definition |
|---|---|
| model calls | calls recorded per run (live: `sigil_observe`, one record per attempt; dry: mock count) |
| latency | wall clock of the program's `run()` |
| prompt / completion tokens | sums over the run's calls (live: provider-reported; dry: estimates over the messages **and** the `response_format` schema) |
| prompt tokens, adjusted | prompt tokens − calls × the calibrated per-call overhead (claude-cc only; 677 tokens in this sweep) |
| accuracy (pass rate) | share of items whose output matches gold under the fixture's verifier. Sentiment: the first label word in the output. Email: the first email address in the output, lowercased. Programs without gold are scored against the K = 1 output of the same run (normalized equality, `sweep.jac` `norm`) |
| fallback rate | items re-run per-item ÷ items batched |
| items re-run | items that failed validation and went through the per-item worker |
| item kind (`analysis.md`) | `bare` (exactly the answer), `wordy` (answer inside other text), `answer_not_first` (the answer is there but another candidate comes first), `no_answer` (no candidate at all), `wrong_answer` |

## 5. Sweep results
The full per-cell tables are in `results/sweep-live/summary.md` (raw) and `analysis.md` §2 (relative to K = 1, preamble-adjusted). Figures:
- `results/sweep-live/tokens_vs_accuracy.png`: raw prompt + completion tokens per run;
- `results/sweep-live/latency_vs_accuracy.png`.

At 50 items (means over 5 runs; Δ against K = 1):

| program | K | calls | Δ prompt, raw | Δ prompt, adjusted | × completion | Δ total tokens, raw | Δ total, adjusted | Δ latency | pass rate |
|---|---|---|---|---|---|---|---|---|---|
| field_extract | 1 | 50 | — | — | 1.0 | — | — | — | 1.000 |
| | 2 | 25.0 | −39% | +1% | 11.2 | −16% | +91% | +32% | 0.988 |
| | 4 | 14.6 | −61% | −29% | 7.5 | −46% | +31% | +6% | 0.984 |
| | 8 | 8.6 | −74% | −45% | 5.4 | −63% | −2% | −2% | 0.988 |
| | all | 1.0 | −91% | −65% | 3.1 | −84% | −41% | +12% | 1.000 |
| review_sentiment | 1 | 50 | — | — | 1.0 | — | — | — | 1.000 |
| | 2 | 27.0 | −35% | +11% | 11.5 | −18% | +94% | +50% | 1.000 |
| | 4 | 17.8 | −56% | −21% | 7.0 | −46% | +28% | +40% | 1.000 |
| | 8 | 15.0 | −63% | −34% | 5.2 | −55% | +3% | +30% | 1.000 |
| | all | 1.0 | −92% | −68% | 4.0 | −86% | −39% | +11% | 0.600 |

"Raw" includes the 677-token per-call overhead, which is what this route actually consumes. "Adjusted" removes it, which is closer to what the program itself sends.

### 5.1 Calls
- **Without fallbacks**, calls follow ceil(N/K) exactly, as in the dry sweep. Fallbacks add one call per re-run item: at 50 items, field_extract K = 8 averaged 8.6 calls against 7 planned, and review_sentiment K = 8 averaged 15.0 against 7.
- **Over the whole sweep**, the four batched settings handled 3,000 items with 870 calls: 720 batched plus 150 fallback, or 0.29 calls per item, against 1.0 at K = 1.

### 5.2 Tokens
- **Prompt.**
  - **Raw:** each saved call saves its 677-token overhead, so raw prompt tokens fall at every K > 1: −35% to −39% at K = 2, about −91% at K = all.
  - **Adjusted:** without that overhead, K = 2 is break-even or slightly worse (+1% / +11%). Each batched call repeats the node's `doc` plus the longer batching rules, and two items can't amortize them. Savings start at K = 4 and reach −65% to −68% at K = all.
  - **Against the dry estimates** (+54% to +70% at K = 2): the dry sweep counted the ~177-token `response_format` schema on every batched call. claude-cc does not send that schema, so the live batched calls are cheaper. On an API that enforces structured output, the dry estimates are the better guide.
- **Completion** grows at every K > 1: at 50 items, ×11 at K = 2, falling to ×3–4 at K = all.
  - A per-item call writes about 14–19 tokens. A batched call at K = 2 writes about 425 tokens for two items, far more than two `{id, result}` entries of a few dozen tokens each.
  - Assuming a fixed cost per batched call plus a cost per item, the 50-item field_extract numbers give roughly **300 tokens per batched call plus 50 per item**. The 50 per item fits the wrapper plus the longer "wordy" answers (§5.4).
  - Where the fixed ~300 comes from is **not verified**: raw replies are not recorded. A likely source is the model's own reasoning, which the provider counts as output.
- **Net, adjusted:** total tokens break even around K = 8 (−2% / +3%), and batching clearly saves only at K = all (−39% / −41%). Below that, the extra completion tokens outweigh the prompt savings. Output is priced 5× input on Haiku, so in dollars the break-even moves to an even larger K.

### 5.3 Latency
Batching does not make these programs faster.
- **Why K = 1 is already fast:** the per-item calls run in parallel 16 at a time, each about 2 s. So K = 1 takes about 2–3 s at 5 items and 9 s at 50 items.
- **Why batched calls are slow:** they take longer each, because they generate many more output tokens.
- **At 5 items,** batching is 2–3× slower: +102% to +192%.
- **At 50 items,** it ranges from −2% to +50%. K = all comes close to K = 1 (+11% / +12%), because one long call replaces about four waves of short ones.
- **Where batching could help:** with less parallelism (a rate-limited API, a smaller pool) or with more items than the pool can absorb in a few waves. Neither was measured.

### 5.4 Accuracy
- **Baseline:** K = 1 scored 1.0 on all 750 items.
- **Batched, strict (as scored):**
  - field_extract: 0.992 at K = 2, 0.989 at K = 4, 0.979 at K = 8, 1.0 at K = all;
  - review_sentiment: 1.0 at K = 2–8, 0.733 at K = all.

Item kinds (`analysis.md` §3) separate the causes:
- **`no_answer`: the batched call describes the work instead of giving the answer.** 108 of the 115 wrong items are this kind.
  - In 3 chunks every item came back this way, with one shared string: two review_sentiment K = all chunks of 50 ("Classified sentiment; no output file written.", "Classified sentiment; output returned inline.") and one field_extract chunk of 5 ("Extracted customer email; returned inline in schema_object_wrapper.").
  - The 3 field_extract `wrong_answer` items are the same failure. Each names only the company address it says it ignored, never the customer's address.
- **`answer_not_first`: the answer is present, but the verifier reads a different email first** ("…ignoring refunds@shopwell.com: emma.johansson@spray.se"). There are 4 such items, all field_extract at K = 2 and K = 8. Counting them as correct raises field_extract to 0.995 at K = 2 and 0.987 at K = 8.
- **`wordy`: correct, but wrapped in a description.** None at K = 1; 28%–65% of items at K > 1. This is the same tendency as `no_answer`, at a stage where the answer survives.

## 6. Fallback rate
From `analysis.md` §4, over all sizes and runs (375 items per program and K):

| program | K | fallback events | ids by reason | items re-run | re-runs failed | fallback ÷ batched calls |
|---|---|---|---|---|---|---|
| field_extract | 2 | 0 | — | 0 | 0 | 0% |
| | 4 | 3 | `ill_typed` 8, `parse_error` 4 (one chunk) | 12 | 0 | 12% |
| | 8 | 1 | `ill_typed` 8 | 8 | 0 | 15% |
| | all | 0 | — | 0 | 0 | 0% |
| review_sentiment | 2 | 6 | `ill_typed` 12 | 12 | 0 | 6% |
| | 4 | 10 | `ill_typed` 32, `missing` 1, `unknown_id` 1 (logged only) | 33 | 0 | 33% |
| | 8 | 5 | `ill_typed` 40 | 40 | 0 | 73% |
| | all | 3 | `ill_typed` 45 | 45 | 0 | 300% |

- **Rates:** the fallback rate is 0–3% of items for field_extract and 3–12% for review_sentiment.
- **Reasons:** 145 of the 151 ids are `ill_typed`, mostly whole chunks whose results came back empty. No `call_error`, `duplicate` or `truncated` occurred (claude-cc doesn't enforce `max_tokens`, so truncation can't occur on this route).
- **Every re-run produced a correct answer.** In every run with fallbacks, accuracy is 1.0.
- **Fallbacks give back part of the call savings, never all of it.** The worst case, review_sentiment at K = all, spent 45 fallback calls on top of 15 batched calls: 60 calls for 375 items, against 375 at K = 1.
- **Cause of the empty results: not verified.** Raw replies are not recorded. One explanation fits the design: claude-cc ignores `response_format`, so if the model names the result field differently, conversion fills the default `result: ""`. That would be the defaults-on-every-field rule doing its job: one bad field fails the item, not the chunk.

## 7. Where accuracy starts to fall
**Rule** (`summarize.jac`): per (program, size), the first K whose mean pass rate over runs is below the lowest K = 1 run. Every K = 1 run here scored 1.0, so any wrong item at K > 1 counts.

| program | 5 items | 20 items | 50 items | overall |
|---|---|---|---|---|
| field_extract | K = 8 (one blank chunk in 5 runs) | — | K = 2 (3 wrong items in 250) | **K = 2** |
| review_sentiment | — | — | K = all (2 of 5 runs scored 0) | **K = all** |

**How to read it:**
- **The field_extract verdict rests on very few items.** At 50 items, K = 2–8 lose 3–4 items in 250 per cell, and 4 of those 10 are `answer_not_first`. That is a few items per cell, against a baseline with no variance at all.
- **review_sentiment is a clear effect:** a whole 50-item chunk without answers, in 2 of 5 runs.
- **Both programs fail the same way:** blank or descriptive answers, not wrong labels or wrong emails. That points at the prompt (§8), not at K as such.

## 8. Discussion and threats to validity
- **Validation is structural.** It checks ids and that each result is non-empty. It cannot tell an answer from a description of the work.
  - The likely cause is the batch `sem` (`BATCH_SEM_RULES`). It keeps the per-item worker's instruction to "give a short result of what you did and where any output landed", and a batched call sometimes takes that literally, for every item in the chunk.
  - The per-item worker carries the same sentence and never did this (0 of 750 items). The `wordy` share also rises with K.
  - **Possible follow-ups** (not done; each needs another live run to measure):
    - **(a)** Reword the batch `sem` to ask for each sub-task's own answer. The batched slot is new code, so this cannot change flag-off output.
    - **(b)** Flag a chunk whose K ≥ 3 results are all one identical string for per-item fallback. This would have caught all three blank chunks, but it would also re-run a legitimately uniform chunk (eight "positive" reviews), so it needs a guard.
    - **(c)** Let a program give an answer check that the validator runs. The compiler does not know an answer's shape in general.
- **claude-cc is not a plain API.**
  - A fixed 677-token overhead per call makes batching look better in raw tokens; both raw and adjusted numbers are given.
  - `max_tokens` and `response_format` are ignored, so budget scaling, truncation and schema cost are not measured, and the result format depends on the prompt alone.
  - The `haiku` alias's resolved model id is not recorded.
  - Completion counts likely include reasoning tokens; not verified.
- **Latency depends on the pool.** Per-item calls already run 16 at a time. On a rate-limited endpoint or a smaller pool, batching's latency picture would differ.
- **Synthetic data, two fixtures, five runs.** The tasks are short single-answer extractions. Longer outputs per item would raise the batched completion and truncation risk on a real API. The course program set was not available.
- **The node `doc` is reused verbatim** ("this one review" while giving K items), by design, so the task does not change.
- **Accuracy uses first-match verifiers.** These under-count a correct answer that follows a distractor (`answer_not_first`, 4 items). `analysis.md` reports both strict and lenient pass rates.

## 9. Reproduction
```bash
# dry (no model): the whole pipeline
jac run --no-serve bench/batching/tools/sweep.jac
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-dry/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-dry/sweep.csv

# live (real calls; refuses unless --max-calls covers the printed estimate). Resumable: re-running
# with the same --out skips the cells already in sweep.csv.
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-live/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-live/sweep.csv
python3 -I bench/batching/tools/live_analysis_py.py bench/batching/results/sweep-live   # needs the local runs/ JSONs
```

When the sweep runs from inside a Claude Code session, unset Claude Code's session variables first (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`), so that the `claude -p` subprocesses start as plain CLI calls on the logged-in account.
