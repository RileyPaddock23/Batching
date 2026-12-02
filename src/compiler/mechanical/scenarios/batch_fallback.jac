"""Scenario: every batched failure mode is caught, logged, and repaired per item.

One batched list fan-out, N = 10 items at K = 4 (chunks [0-3], [4-7], [8-9]),
run against a KeyedMock that breaks EVERY chunk's reply in one way per mode. The
per-item worker echoes its item, so a correct run always ends with
["echo:item-00", ..., "echo:item-09"]. For each mode it checks that

  * the final output equals the expected per-item outputs, in item order;
  * the per-item worker is called exactly once per failed item (and the batched
    slot exactly once per chunk);
  * SIGIL_BATCH_LOG holds exactly the expected fallback records (node, chunk, k,
    ids, reason) and one summary record with the right totals;
  * _BATCH_STATS (the per-run totals the eval runner reads) moves by the same.

    mode               reply of each chunk                        reason       failed ids
    valid              one echo per item                          -            none
    missing            last result dropped                        missing      3, 7, 9
    duplicate          first result repeated                      duplicate    0, 4, 8
    unknown_extra      an extra result with id 9000+first         unknown_id   none (logged only)
    unknown_swap       first result's id replaced by 9000+id      missing +    0, 4, 8
                                                                  unknown_id
    ill_typed          first result is blank                      ill_typed    0, 4, 8
    call_error         the call raises                            call_error   all 10
    parse_error        prose instead of JSON                      parse_error  all 10
    truncated_empty    no text, finish_reason "length"            truncated    all 10
    truncated_partial  JSON cut off mid-value                     truncated    all 10

A last case makes the per-item re-run itself fail for one item: that item keeps
the per-item path's "spawn worker error" text and is counted as fallback_failed.

    jac run --no-serve src/compiler/mechanical/scenarios/batch_fallback.jac
"""

import os;
import sys;
import json;
import tempfile;
import importlib;
import from jaclang.byllm.lib { MockError, MockRawResponse }
import from src.compiler.mechanical.compiler { transpile_ir }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }

glob PROBE_IR: str = """---
name: fallback_probe
description: Echo every item of a list through one worker call each, in input order.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
tools:
  save_outputs:
    sig: "(values) -> path"
    surface: ACT·artifact
    doc: "Write the outputs as JSON to outputs.json. Return the path."
    body: |
      def save_outputs(values) -> str:
          import json
          with open("outputs.json", "w", encoding="utf-8") as f:
              json.dump(values, f)
          return "outputs.json"
walker:
  name: FallbackProbe
  carries:
    items:    { type: list[str], role: input }
    echoes:   { type: list[str], produced_by: echo_items }
    out_file: { type: str, produced_by: save }
nodes:
  - id: echo_items
    type: PARALLEL
    reads: [items]
    writes: [echoes]
    concurrency: { isolation: shared_read }
    doc: "Repeat this one item back."
  - id: save
    type: ACT
    op: save_outputs
    tool: save_outputs
    reads: [echoes]
    writes: [out_file]
  - id: done
    type: RETURN
    reads: [out_file]
edges:
  - {from: echo_items, to: save, modality: mandatory}
  - {from: save, to: done, modality: mandatory}
""";

glob MODE: dict[str, str] = {"batch": "valid", "item_fail": ""};

def responder(slot: str, args: dict[str, any]) -> any {
    if slot.endswith("_batch_worker") {
        its = list(args.get("items") or []);
        rows = [{"id": int(it.id), "result": "echo:" + str(it.item)} for it in its];
        m = MODE["batch"];
        first = int(rows[0]["id"]) if rows else 0;
        if m == "missing" { rows = rows[:-1]; }
        elif m == "duplicate" { rows = rows + [dict(rows[0])]; }
        elif m == "unknown_extra" { rows = rows + [{"id": 9000 + first, "result": "echo:stray"}]; }
        elif m == "unknown_swap" { rows[0]["id"] = 9000 + first; }
        elif m == "ill_typed" { rows[0]["result"] = "   "; }
        elif m == "call_error" { return MockError(error=RuntimeError("provider unavailable")); }
        elif m == "parse_error" { return "Here are your results: they all look fine to me."; }
        elif m == "truncated_empty" { return MockRawResponse(content="", finish_reason="length"); }
        elif m == "truncated_partial" {
            return MockRawResponse(content="{\"schema_object_wrapper\": [{\"id\": " + str(first) + ", \"result\": \"echo:it",
                                   finish_reason="length");
        }
        return rows;
    }
    task = str(args.get("task", ""));
    if MODE["item_fail"] and (task == MODE["item_fail"]) { return MockError(error=RuntimeError("per-item worker down")); }
    return "echo:" + task;
}

# (reason -> [(chunk, ids)], number of per-item fallback calls) per mode
glob EXPECT: dict[str, any] = {
    "valid": [{}, 0],
    "missing": [{"missing": [[0, [3]], [1, [7]], [2, [9]]]}, 3],
    "duplicate": [{"duplicate": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "unknown_extra": [{"unknown_id": [[0, [9000]], [1, [9004]], [2, [9008]]]}, 0],
    "unknown_swap": [{"unknown_id": [[0, [9000]], [1, [9004]], [2, [9008]]], "missing": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "ill_typed": [{"ill_typed": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "call_error": [{"call_error": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "parse_error": [{"parse_error": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_empty": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_partial": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10]
};

def read_log(path: str) -> list[dict[str, any]] {
    if not os.path.exists(path) { return []; }
    with open(path, encoding="utf-8") as fh { return [dict(json.loads(l)) for l in fh if l.strip()]; }
}

with entry:__main__ {
    os.environ["AGIR_TUI"] = "0";
    os.environ["SIGIL_BATCH"] = "1";
    src = transpile_ir(PROBE_IR, "fallback_probe");
    del os.environ["SIGIL_BATCH"];
    d = tempfile.mkdtemp(prefix="sigil_batch_fallback_");
    with open(os.path.join(d, "fallback_probe.jac"), "w", encoding="utf-8") as fh { fh.write(src); }
    os.chdir(d);
    sys.path.insert(0, d);
    mod = importlib.import_module("fallback_probe");
    os.environ["SIGIL_BATCH_K"] = "4";
    items = ["item-" + str(i).zfill(2) for i in range(10)];
    want = ["echo:" + x for x in items];
    log_path = os.path.join(d, "batch_log.jsonl");
    os.environ["SIGIL_BATCH_LOG"] = log_path;
    for mode in ["valid", "missing", "duplicate", "unknown_extra", "unknown_swap", "ill_typed",
                 "call_error", "parse_error", "truncated_empty", "truncated_partial"] {
        MODE["batch"] = mode;
        if os.path.exists(log_path) { os.remove(log_path); }
        before = dict(mod._BATCH_STATS);
        m: any = KeyedMock(model_name="mockllm", responder=responder);
        mod.run("echo the items", m, "", {"items": items});
        with open("outputs.json", encoding="utf-8") as fh { outs = json.load(fh); }
        assert outs == want, mode + ": final output differs from the expected per-item outputs: " + str(outs)[:300];
        (reasons, n_fb) = (dict(EXPECT[mode][0]), int(EXPECT[mode][1]));
        assert m.calls_by_slot.get("echo_items_batch_worker", 0) == 3, mode + ": batched calls " + str(m.calls_by_slot);
        assert m.calls_by_slot.get("echo_items_worker", 0) == n_fb, mode + ": per-item fallback calls " + str(m.calls_by_slot) + ", expected " + str(n_fb);
        recs = read_log(log_path);
        fb = [r for r in recs if r["event"] == "fallback"];
        got: dict[str, list[any]] = {};
        for r in fb {
            assert (r["node"], r["k"]) == ("echo_items", 4), r;
            if r["reason"] not in got { got[r["reason"]] = []; }
            got[r["reason"]].append([int(r["chunk"]), sorted([int(x) for x in r["ids"]])]);
        }
        for rs in got.keys() { got[rs] = sorted(got[rs]); }
        assert got == reasons, mode + ": fallback records " + json.dumps(got) + ", expected " + json.dumps(reasons);
        summ = [r for r in recs if r["event"] == "summary"];
        assert len(summ) == 1, mode + ": expected one summary record, got " + str(summ);
        sm = summ[0];
        assert (sm["items"], sm["k"], sm["chunks"], sm["batched_calls"]) == (10, 4, 3, 3), sm;
        assert (sm["fallback_calls"], sm["items_rerun"], sm["fallback_failed"]) == (n_fb, n_fb, 0), sm;
        after = dict(mod._BATCH_STATS);
        assert int(after["fallback_calls"]) - int(before["fallback_calls"]) == n_fb, mode + ": _BATCH_STATS fallback_calls";
        assert int(after["items_rerun"]) - int(before["items_rerun"]) == n_fb, mode + ": _BATCH_STATS items_rerun";
        assert int(after["batched_calls"]) - int(before["batched_calls"]) == 3, mode + ": _BATCH_STATS batched_calls";
        print("batch_fallback: " + mode.ljust(17) + " output ok, " + str(n_fb).rjust(2) + " per-item fallback call(s), log "
              + (json.dumps(got) if got else "{} (no fallback)"));
    }
    # the per-item re-run fails too: that item keeps the per-item path's error text
    MODE["batch"] = "call_error";
    MODE["item_fail"] = "item-05";
    if os.path.exists(log_path) { os.remove(log_path); }
    m2: any = KeyedMock(model_name="mockllm", responder=responder);
    mod.run("echo the items", m2, "", {"items": items});
    with open("outputs.json", encoding="utf-8") as fh { outs2 = json.load(fh); }
    assert str(outs2[5]).startswith("spawn worker error"), outs2[5];
    assert [o for (i, o) in enumerate(outs2) if i != 5] == [w for (i, w) in enumerate(want) if i != 5], outs2;
    sm2 = [r for r in read_log(log_path) if r["event"] == "summary"][0];
    assert (sm2["fallback_calls"], sm2["fallback_failed"]) == (10, 1), sm2;
    print("batch_fallback: fallback also fails for item 5 -> 'spawn worker error' kept, fallback_failed=1");
    print("batch_fallback: ok (10 failure modes + a failing fallback)");
}
