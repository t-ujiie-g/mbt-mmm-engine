// A full funnel through the wasm-gc entry (MODEL.md "Full funnel"): the runs of the mediators kept
// beside the outcome model, against funnel_results.json, and the labels they give.
//   node --test engine_worker/js/funnel.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, fixtureConfig, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS, LEVELS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { writeInput } from "./host.mjs";
import { closeSummary, engine, inOrder, snake, within } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;
const models = readGolden("funnel.json");
const HORIZON = 6;

// The model of an entry of funnel.json without its first `before` weeks of KPI, which keep their media.
function modelOf(inputs, before) {
  const geo = inputs.geos.length > 1;
  const each = (series, f) => (series === null ? null : glue.isPerGeo(series) ? series.map(f) : f(series));
  const kept = (series) => each(series, (row) => row.slice(before));
  const history = (series) => each(series, (row) => row.slice(0, before));
  return {
    kpi: kept(geo ? inputs.kpi : inputs.kpi[0]),
    ...(geo ? { population: inputs.population } : {}),
    controls: inputs.controls.map(kept),
    channels: inputs.specs.map(({ variable = "media", effect = "roi", ...priors }, i) => ({
      variable,
      effect,
      priors: { ...glue.defaultPriors(engine, variable), ...priors },
      spend: kept(inputs.spend[i]),
      media: kept(inputs.media[i]),
      frequency: kept(inputs.frequency[i]),
      mediaHistory: history(inputs.media[i]),
      frequencyHistory: history(inputs.frequency[i]),
    })),
    periodsPerYear: WEEKS_PER_YEAR,
    config: fixtureConfig(inputs.kpi[0].length, WEEKS_PER_YEAR),
  };
}

const oneChain = (draws) => [{ draws: draws.flat(), divergent: 0 }];

// The runs of an entry of funnel_results.json, with `draws` per model.
function runsOf(golden, draws = golden.draws) {
  const [outcome, ...its] = models[golden.dataset].map((m) => modelOf(m.inputs, golden.weeks_before));
  const mediators = its.map((model, j) => ({ model, movedBy: golden.moved_by[j], chains: oneChain(draws[1 + j]) }));
  const J = mediators.length;
  return { outcome, mediators, chains: oneChain(draws[0]), J, C: outcome.channels.length - J, K: outcome.controls.length, T: glue.rowsOf(outcome.kpi)[0].length };
}

const poolFunnel = ({ outcome, mediators, chains }) => glue.poolRun(engine, outcome, chains, mediators);

// Builds and keeps the mediators and builds the outcome model: `summarise` then pools its chains.
function summaryOf(run, multipliers = [1]) {
  glue.poolRun(engine, run.outcome, [], run.mediators);
  return glue.summarise(engine, run.chains, multipliers, run.T, run.C, run.J);
}

const golden = readGolden("funnel_results.json");
const close = (got, want, at) => assert.ok(closeSummary(got, want, at, 1e-10));
const partsClose = (channel, i, want, name) =>
  [channel.parts.direct, ...channel.parts.mediators].forEach((part, p) => {
    if (part !== null) close(part[name], want, (v) => v[i][p]);
    else assert.equal(want.mean[i][p], 0);
  });

test("the summary of a full funnel is funnel_results.json within 1e-10, a part it does not take null", () => {
  for (const g of golden) {
    const run = runsOf(g);
    const got = summaryOf(run, g.multipliers);
    const want = g.results;
    got.baseline.forEach((s, t) => close(s, want.baseline, (v) => v[t]));
    close(got.baselineShare, want.baseline_share, (v) => v);
    assert.equal(got.channels.length, run.C);
    got.contributions.forEach((series, i) => series.forEach((s, t) => close(s, want.contributions, (v) => v[t][i])));
    got.channels.forEach((channel, i) => {
      for (const key of ["contribution", "roi", "share", "marginalRoi"]) close(channel[key], want[snake(key)], (v) => v[i]);
      channel.responseCurve.forEach((s, m) => close(s, want.response_curves, (v) => v[i][m]));
      for (const key of ["contribution", "roi", "share"]) partsClose(channel, i, want[`${key}_parts`], key);
      channel.parts.mediators.forEach((part, j) => assert.equal(part !== null, g.moved_by[j].includes(i)));
    });
    assert.equal(got.mediators.length, run.J);
    got.mediators.forEach((m, j) => {
      m.own.forEach((s, t) => close(s, want.own, (v) => v[t][j]));
      close(m.ownTotal, want.own_total, (v) => v[j]);
    });
    for (const { members, roi } of g.pooled_roi) {
      const groupOf = Array.from({ length: run.C }, (_, i) => (members.includes(i) ? 0 : -1));
      const layers = glue.layers(engine, groupOf, run.C);
      close(members.length === run.C ? layers.all.roi : layers.groups[0], roi, (v) => v);
      assert.equal(layers.channels.length, run.C);
    }
  }
});

test("the spans, curves, trials and reallocation of a full funnel are funnel_results.json within 1e-10", () => {
  for (const g of golden) {
    const run = runsOf(g);
    poolFunnel(run);
    const { C, J } = run;
    const spans = glue.spans(engine, C, g.spans, J);
    spans.forEach((span, k) => {
      const want = g.spans[k];
      span.spend.forEach((v, i) => assert.ok(within(v, want.spend[i], 1e-12)));
      close(span.baseline, want.baseline, (v) => v);
      span.own.forEach((s, j) => close(s, want.own, (v) => v[j]));
      span.channels.forEach((channel, i) => {
        for (const key of ["contribution", "activity", "roi", "share"]) {
          close(channel[key], want[key], (v) => v[i]);
          partsClose(channel, i, want[`${key}_parts`], key);
        }
      });
    });
    for (const { periods, channels, trial } of g.period_sets) {
      const curves = glue.periodCurves(engine, periods, g.period_multipliers);
      assert.deepEqual(curves.map((c) => c.channel), channels.map((c) => c.channel));
      curves.forEach((c, i) => c.curve.forEach((s, m) => close(s, channels[i].curve, (v) => v[m])));
      const tried = glue.periodTrial(engine, periods, trial.multipliers);
      close(tried.total, trial.total, (v) => v);
    }
    const [want] = g.reallocation;
    const found = glue.reallocate(engine, C);
    found.channels.forEach((c, i) => assert.equal(c.steps, want.steps_taken[i]));
    close(found.uplift, want.uplift, (v) => v);
  }
});

const columns = (rows) => rows[0].map((_, i) => rows.map((row) => row[i]));

test("the forecast, the next move and the holdout of a full funnel are funnel_results.json", () => {
  for (const g of golden) {
    const run = runsOf(g);
    poolFunnel(run);
    const { C, J, K } = run;
    const plan = { horizon: HORIZON, controls: new Array(K).fill(null), media: columns(g.plan.media), frequency: columns(g.plan.frequency) };
    const got = glue.forecast(engine, K, C, { ...plan, noiseSeed: g.plan.noise_seed }, J);
    for (const key of ["baseline", "expected", "predicted"]) got[key].forEach((s, h) => close(s, g.forecast[key], (v) => v[h]));
    got.own.forEach((series, j) => series.forEach((s, h) => close(s, g.forecast.own, (v) => v[h][j])));
    got.ownTotals.forEach((s, j) => close(s, g.forecast.own_totals, (v) => v[j]));
    close(got.uplift, g.forecast.uplift, (v) => v);

    const last = (model, n) => {
      const cut = (series) => (glue.isPerGeo(series) ? series.map((row) => row.slice(-HORIZON)) : series.slice(-HORIZON));
      return { kpi: cut(model.kpi), controls: model.controls.map(cut), channels: model.channels.slice(0, n).map((c) => ({ media: cut(c.media), frequency: c.frequency && cut(c.frequency) })) };
    };
    const actual = [last(run.outcome, C), ...run.mediators.map((m) => last(m.model, m.model.channels.length))];
    glue.heldOut(engine, actual[0], actual.slice(1)).forEach((v, h) => assert.ok(within(v, g.held_out[h], 1e-10)));
    assert.throws(() => glue.heldOut(engine, actual[0]), /input/);

    if (g.next_move) {
      poolFunnel(runsOf(g, g.next_move.points));
      const move = glue.nextMove(engine, K, C, { ...plan, seed: g.next_move.seed }, J);
      for (const key of ["ratio", "directRatio"]) move[key].forEach((v, i) => assert.ok(within(v, g.next_move[snake(key)][i], 1e-9)));
      assert.ok(within(move.effectiveDraws, g.next_move.effective_draws, 1e-9));
      assert.ok(!move.flags.includes("few_effective_draws"));
    }
    if (run.outcome.population) {
      const media = actual[0].channels.map((c) => c.media);
      const frequency = actual[0].channels.map((c) => c.frequency);
      const rows = media.map((series) => glue.rowsOf(series).length);
      assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media, frequency, seed: 0 }, 0, rows), { code: "input" });
    }
  }
});

const lowest = (...labels) => LEVELS[Math.max(...labels.map((l) => LEVELS.indexOf(l)))];
const OF_THE_DIRECT_PART = ["prior_dominated", "wide_interval", "moderate_interval", "small_effect"];

test("a path has the lowest label of its two models, and a total's flags drop what is of the direct part alone", () => {
  const run = runsOf(golden[0]);
  run.mediators[1].chains[0].divergent = 1;
  const its = run.mediators.map((m) => {
    glue.build(engine, m.model);
    return glue.summarise(engine, m.chains, [1], run.T, m.model.channels.length);
  });
  const got = summaryOf(run);
  got.channels.forEach((channel, i) => {
    const { direct, mediators } = channel.parts;
    const total = channel.reliability;
    const flags = new Set(direct.flags.filter((f) => !OF_THE_DIRECT_PART.includes(f)));
    const ratio = channel.contribution.q95 / channel.contribution.q05;
    assert.ok(within(total.intervalRatio, ratio, 1e-12));
    if (ratio > 3) flags.add(ratio > 6 ? "wide_interval" : "moderate_interval");
    if (channel.share.q50 < 0.02) flags.add("small_effect");
    mediators.forEach((part, j) => {
      if (part === null) return;
      const own = its[j].channels[golden[0].moved_by[j].indexOf(i)].reliability;
      const through = got.mediators[j].reliability;
      assert.equal(part.label, lowest(own.label, through.label));
      assert.deepEqual(part.flags, inOrder([...new Set([...own.flags, ...through.flags])]));
      for (const f of ["not_converged", "divergent_transitions", "many_divergent_transitions"]) if (part.flags.includes(f)) flags.add(f);
    });
    assert.deepEqual(total.flags, inOrder([...flags]));
  });
  assert.ok(!got.run.flags.includes("many_divergent_transitions"));
  assert.ok(got.channels.some((c) => c.reliability.flags.includes("many_divergent_transitions")));
});

test("a mediator that is the KPI again lowers every channel, and one that brings less than nothing its paths", () => {
  const run = runsOf(golden[0]);
  const [searches] = run.mediators;
  const kpi = run.outcome.kpi;
  const outcome = { ...run.outcome, channels: run.outcome.channels.slice(0, run.C + 1).map((c, i) => (i < run.C ? c : { ...c, media: kpi, mediaHistory: [] })) };
  const drop = searches.model.channels.length;
  const copy = { ...run, J: 1, outcome, chains: null, mediators: [{ ...searches, model: { ...searches.model, kpi } }] };
  const n = glue.build(engine, outcome);
  copy.chains = oneChain([new Array(n).fill(0), new Array(n).fill(0)]);
  const p = glue.build(engine, copy.mediators[0].model);
  // Shares and ROIs of the mediator far past what there is of it.
  const large = [...new Array(drop).fill(12), ...new Array(p - drop).fill(0)];
  copy.mediators[0].chains = oneChain([large, large]);
  const got = summaryOf(copy);
  assert.ok(got.run.flags.includes("kpi_like_mediator"));
  got.channels.forEach((c) => assert.ok(c.reliability.label === "low" && c.reliability.flags.includes("kpi_like_mediator")));
  assert.ok(got.mediators[0].ownTotal.q50 < 0);
  assert.ok(got.mediators[0].reliability.flags.includes("negative_own"));
  const through = got.channels[golden[0].moved_by[0][0]];
  assert.ok(through.parts.mediators[0].flags.includes("negative_own"));
  assert.ok(!through.reliability.flags.includes("negative_own"));
});

test("a mediator is kept with a channel of the outcome model for each of its own, until a reset or a build", () => {
  const run = runsOf(golden[0]);
  const [first] = run.mediators;
  writeInput(engine, []);
  engine.mmm_reset();
  assert.equal(engine.mmm_keep_mediator(), ERROR_INPUT, "no run");
  glue.build(engine, first.model);
  writeInput(engine, first.movedBy);
  assert.equal(engine.mmm_keep_mediator(), ERROR_INPUT, "no chain");
  glue.pool(engine, first.chains);
  for (const movedBy of [[0], [0, 1, 2], [0, 0.5], [0, NaN], [0, -1]]) {
    writeInput(engine, movedBy);
    assert.equal(engine.mmm_keep_mediator(), ERROR_INPUT);
  }
  writeInput(engine, first.movedBy);
  assert.equal(engine.mmm_keep_mediator(), 1);
  assert.equal(engine.mmm_quick(), ERROR_INPUT, "its model is no longer the one built last");
  // Mediators that are not those of the model are refused by every export that reads them.
  const refused = () => {
    writeInput(engine, [1]);
    return engine.mmm_summarise();
  };
  glue.poolRun(engine, run.outcome, run.chains, [first]);
  assert.equal(refused(), ERROR_INPUT);
  glue.poolRun(engine, run.outcome, run.chains, [...run.mediators].reverse());
  assert.equal(refused(), ERROR_INPUT);
  glue.poolRun(engine, first.model, first.chains, [first, first, first]);
  assert.equal(refused(), ERROR_INPUT);
  // An event is read from a model without mediators.
  poolFunnel(run);
  writeInput(engine, [...new Array(2 * run.K + 2 * run.C + 1).fill(0), 0, 1]);
  assert.equal(engine.mmm_event_effect(1, 1, 0, 0), ERROR_INPUT);
  // A build on its own forgets them.
  glue.build(engine, run.outcome);
  glue.pool(engine, run.chains);
  assert.ok(refused() > 0);
});
