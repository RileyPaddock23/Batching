# Batching LLM calls in AG-IR loops: report

> **Status: skeleton.** Sections marked **TBD (live sweep)** are filled in from the live sweep (`results/sweep-live-<time>/`). The numbers below that come from the dry sweep only check the pipeline: in a dry run the model is a mock, so pass rate is 1.0 by construction and latency is mock latency.

## 1. Summary
**TBD (live sweep).** Three or four sentences: what the pass does, how many calls and tokens it saves at which K, what it costs in accuracy, the fallback rate, and the K where accuracy starts to fall.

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
  - Development fixtures: `review_sentiment` (label sentiment), `field_extract` (extract the customer's email).
  - Course programs with a list-driven `PARALLEL`: **TBD (frozen set path)**.
- **Data.** 50 hand-written synthetic items per fixture, with gold answers. Sizes 5/20/50 are prefixes.
- **Model.** **TBD**: `claude-cc/haiku` on Claude Max through the Claude Code CLI. It ignores `max_tokens` and `response_format`, and carries a ~16k-token cached preamble per call (measured with `--calibrate`).
- **Grid.** K ∈ {1 (baseline), 2, 4, 8, all} × sizes {5, 20, 50} × **TBD** runs per cell (≥ 5).
- **Machine.** 12 CPUs; jac 0.40.2; Python 3.14; date **TBD**.
- **Command.** `jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls <N>`; see §9.

## 4. Metrics
| metric | definition |
|---|---|
| model calls | calls recorded per run (live: `sigil_observe`, one record per attempt; dry: mock count) |
| latency | wall clock of the program's `run()` |
| prompt / completion tokens | sums over the run's calls (live: provider-reported; dry: estimates over the messages **and** the `response_format` schema) |
| prompt tokens, adjusted | prompt tokens − calls × the calibrated per-call preamble (claude-cc only) |
| accuracy (pass rate) | share of items whose output matches gold under the fixture's verifier; programs without gold are scored against the K = 1 output of the same run (normalized equality, `sweep.jac` `norm`) |
| fallback rate | items re-run per-item ÷ items batched |
| items re-run | items that failed validation and went through the per-item worker |

## 5. Sweep results
**TBD (live sweep)**: `results/sweep-live-<time>/summary.md` tables, and the figures:
- `tokens_vs_accuracy.png`
- `latency_vs_accuracy.png`

**Pipeline check (dry sweep, `results/sweep-dry/`).** Calls follow ceil(N/K) exactly. Token **estimates** show the structural effect of batching:
- each batched call adds a ~177-token result schema;
- it saves the ~120-token per-item instructions for every extra item in the chunk;
- each result gains an `{id, result}` wrapper.

So at K = 4 prompt tokens stay roughly flat while calls drop about 4×, and only larger K saves prompt tokens. See `results/sweep-dry/summary.md`.

### 5.1 Calls
**TBD**

### 5.2 Tokens
**TBD**. Report raw and preamble-adjusted values on claude-cc.

### 5.3 Latency
**TBD**

### 5.4 Accuracy
**TBD**

## 6. Fallback rate
**TBD (live sweep)**: the fallback rate and items re-run per (program, size, K), the reasons from the logs (`missing` / `duplicate` / `unknown_id` / `ill_typed` / `call_error` / `truncated` / `parse_error`), and how much of the call savings fallbacks give back.

## 7. Where accuracy starts to fall
**TBD (live sweep)**. Rule (`summarize.jac`): per (program, size), the first K whose mean pass rate over runs is below the lowest K = 1 run. Report it per size and overall.

## 8. Discussion and threats to validity
- **claude-cc is not a plain API.** The per-call preamble inflates raw prompt tokens, so savings are shown adjusted too. `max_tokens` is not enforced, so budget and truncation effects are not measured. The `claude -p` start-up adds a fixed latency per call, which favors batching.
- **Synthetic data, two fixtures, small N.** **TBD:** how far results generalize, and the course program set.
- **The node `doc` is reused verbatim** ("this one review" while giving K items), by design, so the task does not change.
- **TBD**

## 9. Reproduction
```bash
# dry (no model): the whole pipeline
jac run --no-serve bench/batching/tools/sweep.jac
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-dry/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-dry/sweep.csv

# live (real calls; refuses unless --max-calls covers the printed estimate)
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471
```
