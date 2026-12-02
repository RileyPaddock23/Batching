"""Batched lowering of list-driven PARALLEL fan-outs (the batching pass).

The analysis decides (concurrency.batch_candidates); this module only EMITS, from
the `batch:` field the SIGIL_BATCH pre-pass recorded on the instruction. The
compiler calls it from a few hooks that run only when SIGIL_BATCH is set, so with
batching off none of this runs and the emitted module is byte-identical to the
unbatched compiler's.

Everything emitted here sits between marker comments, so the batched additions
can be told apart from the per-item lowering they extend (and a test can check
that removing them gives back the flag-off module exactly).

  Step 2: the batched slot. For an eligible node `x`:
    obj XBatchItem   { has id: int = -1; has item: str = ""; }
    obj XBatchResult { has id: int = -1; has result: str = ""; }
    def x_batch_worker(items: list[XBatchItem]) -> list[XBatchResult]
        by llm(max_tokens=_batch_budget(_BATCH_K.get("x", k), per_item), max_output_retries=0);
  next to the per-item `x_worker`, which stays (K=1 runs it, and the per-item
  fallback re-runs failed items through it).
"""

import from .concurrency { _fanout_list_carry }

# What the batched slot is told, after the node's own doc. It replaces the
# per-item worker's "You are ONE parallel worker ..." sentence, which would
# contradict K items, and keeps that sentence's instruction about WHAT to return
# ("a short result of what you did and where any output landed"), so a batched
# result has the same shape as a per-item one.
glob BATCH_SEM_RULES: str = "You are a parallel worker handling several independent sub-tasks from a larger fan-out; each comes as an item with an integer id. Do each item's sub-task fully, exactly as if it were the only one, and give a short result of what you did and where any output landed. Return exactly one result per input item, with that item's id copied unchanged. Do not merge, split, skip, reorder or invent items, and never let one item's content affect another item's result.";

# The node's `batch:` field when the batched lowering applies to it, else None.
# Only an eligible decision counts, and only if its list carry is the one the
# lowering itself fans out over (the field is advisory input: if the IR changed
# under it, the node lowers per-item).
def batch_active(n: any, carries: any) -> any {
    if not isinstance(n, dict) { return None; }
    b = n.get("batch");
    if (not isinstance(b, dict)) or (b.get("eligible") is not True) { return None; }
    if str(b.get("list_carry") or "") != _fanout_list_carry(n, carries if isinstance(carries, dict) else {}) { return None; }
    return b;
}

# Module-level state the batched code shares, emitted once per module ahead of
# the first batched slot: the effective K per node. The fan-out (Step 3) records
# the K it runs with here before calling the batched slot, so the slot's budget
# scales with the K actually used (SIGIL_BATCH_K, or every item for "all");
# until then the IR's k is the default.
def batch_state_src() -> list[str] {
    return [
        "# ----- batching runtime (SIGIL_BATCH) -----",
        "glob _BATCH_K: dict[str, int] = {};",
        # The K a batched fan-out runs with: SIGIL_BATCH_K at run time (a count,
        # or "all" for one call over every item), else the IR's k. 1 or less runs
        # the per-item path, which stays in the module for exactly that.
        "def _batch_k(k_default: int, n: int) -> int {",
        "    import os;",
        "    raw = str(os.environ.get(\"SIGIL_BATCH_K\", \"\")).strip().lower();",
        "    k = k_default;",
        "    if raw == \"all\" { k = n; }",
        "    elif raw.isdigit() and (int(raw) > 0) { k = int(raw); }",
        "    return max(1, k);",
        "}",
        # A chunk crosses the `flow` boundary as a JSON string of [id, item]
        # pairs: jac 0.40's ownership check lets only deep-immutable values
        # (int/float/bool/str/bytes, or imm/moved ones) into a flow, and a list of
        # objects is neither. The chunk walker rebuilds its typed items.
        "def _batch_payload(rows: list[list[any]]) -> str {",
        "    import json;",
        "    return json.dumps(rows);",
        "}",
        "def _batch_payload_rows(payload: str) -> list[list[any]] {",
        "    import json;",
        "    return list(json.loads(payload));",
        "}",
        # Put every chunk's results back into item order. STRICT: a failed chunk,
        # or a chunk whose result ids are not exactly its item ids (missing,
        # duplicated or unknown), stops the run with the reason rather than
        # producing a silently wrong carry.
        "def _batch_unpack_strict(nid: str, n: int, sibs: list[any]) -> list[str] {",
        "    out: list[str] = [\"\"] * n;",
        "    for s in sibs {",
        "        if not s.ok {",
        "            raise RuntimeError(\"batched PARALLEL \" + nid + \": chunk \" + str(s.cidx) + \" failed: \" + str(s.error));",
        "        }",
        "        want = sorted([int(it.id) for it in list(s.items)]);",
        "        got = sorted([int(r.id) for r in list(s.results)]);",
        "        if got != want {",
        "            raise RuntimeError(\"batched PARALLEL \" + nid + \": chunk \" + str(s.cidx) + \" answered ids \" + str(got) + \" for items \" + str(want) + \" (missing, duplicate or unknown ids)\");",
        "        }",
        "        for r in list(s.results) { out[int(r.id)] = str(r.result); }",
        "    }",
        "    return out;",
        "}"
    ];
}

def batch_state_end() -> str {
    return "# ----- end batching runtime -----";
}

# The batched slot for one eligible node: item and result objects, the def, its
# sem. `per_item` is the per-item worker's own budget (_slot_budget("str")); 0
# means SIGIL_SLOT_BUDGET turned budgets off, so the batched slot is uncapped too.
def emit_batch_slot(n: dict[str, any], b: dict[str, any], per_item: int) -> list[str] {
    import from .compiler { _q, _safe }
    nid = str(n.get("id", ""));
    sid = str(_safe(nid));
    item_obj = str(b["item_obj"]);
    result_obj = str(b["result_obj"]);
    bw = str(b["batch_worker"]);
    k = int(b.get("k") or 1);
    out: list[str] = [f"# ----- batched slot for PARALLEL {nid} (SIGIL_BATCH) -----"];
    out.append(f"obj {item_obj} {{");
    out.append("    has id: int = -1;");
    out.append("    has item: str = \"\";");
    out.append("}");
    out.append(f"sem {item_obj} = {_q('One sub-task of the fan-out, tagged with its id.')};");
    out.append(f"sem {item_obj}.id = {_q('The item id. Copy it unchanged into the result for this item.')};");
    out.append(f"sem {item_obj}.item = {_q('The sub-task, exactly as a single worker would receive it.')};");
    # Defaults on every field: byLLM converts the whole list at once, so one
    # missing or mistyped field would otherwise fail the chunk; a defaulted one
    # is caught item by item by the validation instead.
    out.append(f"obj {result_obj} {{");
    out.append("    has id: int = -1;");
    out.append("    has result: str = \"\";");
    out.append("}");
    out.append(f"sem {result_obj} = {_q('The result for exactly one item.')};");
    out.append(f"sem {result_obj}.id = {_q('The id of the item this result answers.')};");
    out.append(f"sem {result_obj}.result = {_q('The result for that item alone.')};");
    # max_output_retries=0: a chunk that does not convert goes to the per-item
    # fallback rather than being retried K items at a time.
    opts = "max_output_retries=0";
    if per_item > 0 {
        opts = f"max_tokens=_batch_budget(_BATCH_K.get({_q(sid)}, {k}), {per_item}), " + opts;
    }
    out.append(f"def {bw}(items: list[{item_obj}]) -> list[{result_obj}] by llm({opts});");
    doc = str(n.get("doc") or "").strip();
    out.append(f"sem {bw} = {_q((doc + ' ' if doc else '') + BATCH_SEM_RULES)};");
    out.append(f"# ----- end batched slot {nid} -----");
    return out;
}

# The fan-out of a batched node: the body lines that replace the per-item
# launch-and-join in the node's walker ability. `fork_sib` is the per-item
# launcher (kept for K <= 1), `fork_batch` the chunk launcher, `join_line` the
# node's join written over `_results` (compiler._parallel_join, so the batched and
# per-item paths join identically). The words "visit"/"disengage" must never
# appear here: the walker emitter skips a node's successor visits when its body
# mentions them.
def emit_batch_fanout(nid: str, b: dict[str, any], fork_sib: str, fork_batch: str, join_line: str) -> list[str] {
    import from .compiler { _q, _safe }
    sid = str(_safe(nid));
    k = int(b.get("k") or 1);
    return [
        f"        # ----- batched fan-out (SIGIL_BATCH) -----",
        "        _results: list[str] = [];",
        f"        _bk = _batch_k({k}, len(_tasks));",
        "        if _bk <= 1 {",
        f"            _futs = [{fork_sib}(_t, _i) for (_i, _t) in enumerate(_tasks)];",
        "            _sibs = [wait _f for _f in _futs];",
        "            _results = [_s.result for _s in _sibs];",
        "        } else {",
        # the K every chunk's budget is computed from (one value for the whole
        # batch phase: llm(...) writes its params onto the shared llm object)
        f"            _BATCH_K[{_q(sid)}] = _bk;",
        "            _chunks: list[str] = [];",
        "            _cur: list[list[any]] = [];",
        "            for (_i, _t) in enumerate(_tasks) {",
        "                _cur.append([_i, _t]);",
        "                if len(_cur) >= _bk { _chunks.append(_batch_payload(_cur)); _cur = []; }",
        "            }",
        "            if _cur { _chunks.append(_batch_payload(_cur)); }",
        f"            _bfuts = [{fork_batch}(_c, _ci) for (_ci, _c) in enumerate(_chunks)];",
        "            _bsibs = [wait _f for _f in _bfuts];",
        f"            _results = _batch_unpack_strict({_q(sid)}, len(_tasks), _bsibs);",
        "        }",
        join_line,
        "        # ----- end batched fan-out -----"
    ];
}

# The chunk walker and its launcher, emitted after the node's per-item sibling.
# One walker per chunk calls the batched slot once; a call that raises (no
# answer, or one that does not convert) marks the chunk failed instead of
# aborting its siblings. The launcher is a FUNCTION for the same reason as the
# per-item fork: `flow` inline in a comprehension late-binds its variables.
def emit_batch_sib(walker_name: str, b: dict[str, any], fork_batch: str) -> list[str] {
    item_obj = str(b["item_obj"]);
    result_obj = str(b["result_obj"]);
    bw = str(b["batch_worker"]);
    return [
        f"# ----- batched chunk walker for {bw} (SIGIL_BATCH) -----",
        "",
        f"walker {walker_name} {{",
        "    has payload: str = \"[]\";",
        "    has cidx: int = 0;",
        f"    has items: list[{item_obj}] = [];",
        f"    has results: list[{result_obj}] = [];",
        "    has ok: bool = True;",
        "    has error: str = \"\";",
        "    can run with Root entry {",
        "        try {",
        f"            self.items = [{item_obj}(id=int(_p[0]), item=str(_p[1])) for _p in _batch_payload_rows(self.payload)];",
        f"            self.results = list({bw}(self.items));",
        "        } except Exception as _e {",
        "            self.error = str(_e)[:300];",
        "            self.ok = False;",
        "        }",
        "    }",
        "}",
        "",
        f"def {fork_batch}(payload: str, c: int) -> any {{",
        f"    return flow (root spawn {walker_name}(payload=payload, cidx=c));",
        "}",
        f"# ----- end batched chunk walker {bw} -----"
    ];
}
