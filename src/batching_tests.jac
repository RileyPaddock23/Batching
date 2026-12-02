"""Regression tests for the PARALLEL lowering that the batching work builds on.

Standalone (a non-annex name, named explicitly on the CI line like
lowering_fix_tests.jac): `jac test` loads an annex's module inside a one-level
synthetic package, where the mechanical compiler's `...` imports cannot resolve,
so src/compiler/mechanical/*.test.jac cannot load. This file imports the compiler
from `src/` instead.

  * the fan-out launched siblings with `flow` inline in a comprehension; `flow`
    defers its expression into a pool thread as a closure over the comprehension
    variables, so with more items than pool threads most siblings ran on the LAST
    item (50 items -> 17 distinct worker inputs). Each sibling is now launched by a
    per-node fork function whose parameters are bound per call. The runtime check
    is src/compiler/mechanical/scenarios/fanout_binding.jac.

Run with `jac test src/batching_tests.jac`.
"""

import from .compiler.mechanical.compiler { transpile_ir }

glob LIST_FANOUT_IR: str = """---
name: list_fanout
description: Label every review in a list, one worker call each.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
walker:
  name: ListFanout
  carries:
    reviews: { type: list[str], role: input }
    labels:  { type: list[str], produced_by: label_reviews }
    summary: { type: str, produced_by: summarize }
nodes:
  - id: label_reviews
    type: PARALLEL
    reads: [reviews]
    writes: [labels]
    concurrency: { isolation: shared_read }
    doc: "Label this one review."
  - id: summarize
    type: GENERATE
    reads: [labels]
    writes: [summary]
    doc: "Summarize the labels in one sentence."
  - id: done
    type: RETURN
    reads: [summary]
edges:
  - {from: label_reviews, to: summarize, modality: mandatory}
  - {from: summarize, to: done, modality: mandatory}
""";

# The old inline launch: `flow` inside the comprehension that walks the sub-tasks.
def _inline_flow_lines(src: str) -> list[str] {
    return [ln for ln in src.splitlines() if ("[flow (" in ln) and (" for (" in ln)];
}

test "a list-driven PARALLEL launches every sibling through its own fork function" {
    src = transpile_ir(LIST_FANOUT_IR, "list_fanout");
    assert "        _futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src, src[-3000:];
    assert "def _fork_sib_label_reviews(t: str, i: int) -> any {" in src;
    assert "    return flow (root spawn ListFanoutLabelReviewsSib(task=t, idx=i));" in src;
    assert _inline_flow_lines(src) == [], _inline_flow_lines(src);
}

test "fixed-branch and degenerate fan-outs are launched through the fork too" {
    spawn_ir = LIST_FANOUT_IR.replace("    concurrency: { isolation: shared_read }",
                                      "    concurrency: { isolation: shared_read, spawn: [\"a\", \"b\", \"c\"] }")
                             .replace("    reads: [reviews]\n    writes: [labels]", "    reads: []\n    writes: [labels]");
    task_ir = LIST_FANOUT_IR.replace("    reads: [reviews]\n    writes: [labels]", "    reads: []\n    writes: [labels]");
    for (ir, tasks) in [(spawn_ir, "_tasks = [\"a\", \"b\", \"c\"];"), (task_ir, "_tasks = [self.task];")] {
        src = transpile_ir(ir, "list_fanout");
        assert tasks in src, src[-3000:];
        assert "_futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
        assert _inline_flow_lines(src) == [], _inline_flow_lines(src);
    }
}

test "two PARALLEL nodes get two fork functions, each launching its own sibling walker" {
    two_ir = LIST_FANOUT_IR.replace("""  - id: summarize
    type: GENERATE
    reads: [labels]
    writes: [summary]
    doc: "Summarize the labels in one sentence.\"""", """  - id: summarize
    type: PARALLEL
    reads: [labels]
    writes: [summary]
    concurrency: { isolation: shared_read }
    doc: "Explain this one label.\"""");
    src = transpile_ir(two_ir, "list_fanout");
    assert "_futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
    assert "_futs = [_fork_sib_summarize(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
    assert "    return flow (root spawn ListFanoutLabelReviewsSib(task=t, idx=i));" in src;
    assert "    return flow (root spawn ListFanoutSummarizeSib(task=t, idx=i));" in src;
}

test "the fan-out still continues to its successor and joins into the write carry" {
    src = transpile_ir(LIST_FANOUT_IR, "list_fanout");
    body = src[src.index("_futs = [_fork_sib_label_reviews("):];
    body = body[:body.index("\n    }")];
    # the join and the successor visit come after the launch, in the same ability
    assert "self.labels = list(_as_list_carry([_s.result for _s in _sibs]));" in body, body;
    assert "visit [-->][?:Summarize];" in body, body;
}
