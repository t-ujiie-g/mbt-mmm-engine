// Models of several geos through the wasm-gc entry (MODEL.md "Geography").
//   node --test engine_worker/js/geo.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, loadDataset, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { writeInput } from "./host.mjs";
import { C, FIXTURE, T, benchEngine, call, closeSummary, dataset, engine, geoSmall, nationalSeries, snake, withHistory, within } from "./testing.mjs";

const { input: ERROR_INPUT, data: ERROR_DATA } = ERRORS;

// Builds geo_small through the glue and pools the draws of its entry of geo_results.json.
function poolGeo() {
  const { d, model } = geoSmall();
  const golden = readGolden("geo_results.json").geo_small;
  const n = glue.build(engine, model);
  glue.pool(engine, [{ draws: golden.draws.flat(), divergent: 0 }]);
  return { d, golden, n, T: d.kpi[0].length, C: d.channels.length, K: d.controls.length };
}

test("a geo model built through the glue is that of the engine called directly: quick estimate and chain bit for bit", () => {
  const { d, model } = geoSmall();
  const n = glue.build(engine, model);
  assert.equal(n, readGolden("geo.json").geo_small.n_params);
  assert.equal(loadDataset(benchEngine, d, WEEKS_PER_YEAR), n);
  const mode = glue.quick(engine);
  benchEngine.bench_quick(1);
  assert.equal(mode.length, n);
  for (let i = 0; i < n; i++) assert.equal(mode[i], benchEngine.bench_quick_theta(i), `coordinate ${i}`);
  // And the reference's mode within the bound of the MoonBit test.
  readGolden("quick_geo.json").geo_small.theta.forEach((v, i) => assert.ok(Math.abs(mode[i] - v) <= 1e-2, `coordinate ${i}`));
  const [seed, chain, warmup, draws, accept] = [20261205, 1, 20, 8, 0.99];
  const got = glue.chain(engine, { seed, chain, warmup, draws, targetAccept: accept });
  assert.equal(got.draws.length, draws * n);
  benchEngine.bench_sampler_prepare(chain + 1, warmup, draws, accept, 0);
  benchEngine.bench_sampler_start(seed, chain);
  assert.equal(benchEngine.bench_sampler_advance(warmup + draws), 0);
  for (let k = 0; k < draws; k++) {
    for (let i = 0; i < n; i++) assert.equal(got.draws[k * n + i], benchEngine.bench_sampler_draw(i, chain, k));
  }
  assert.equal(got.divergent, benchEngine.bench_sampler_divergent(chain));
  assert.equal(got.step, benchEngine.bench_sampler_step(chain));
});

test("the results of a geo model over the draws of geo_results.json are geo_results.json within 1e-10", () => {
  const { golden, T, C } = poolGeo();
  const same = (got, want, at, what) => assert.ok(closeSummary(got, want, at, 1e-10), what);
  const found = glue.summarise(engine, [], golden.multipliers, T, C);
  const want = golden.results;
  found.baseline.forEach((s, t) => same(s, want.baseline, (v) => v[t], `baseline ${t}`));
  found.contributions.forEach((series, i) => series.forEach((s, t) => same(s, want.contributions, (v) => v[t][i], `contribution ${i} ${t}`)));
  same(found.baselineShare, want.baseline_share, (v) => v, "baseline share");
  found.channels.forEach((c, i) => {
    for (const key of ["contribution", "roi", "share", "marginalRoi"]) same(c[key], want[snake(key)], (v) => v[i], `${key} ${i}`);
    c.responseCurve.forEach((s, k) => same(s, want.response_curves, (v) => v[i][k], `curve ${i} ${k}`));
  });

  const layers = glue.layers(engine, [0, 1, 0], C);
  golden.pooled_roi.forEach(({ members, roi }) => same(members.length === C ? layers.all.roi : layers.groups[0], roi, (v) => v, `pooled ${members}`));

  glue.spans(engine, C, golden.spans).forEach((got, j) => {
    const span = golden.spans[j];
    assert.ok(within(got.kpi, span.kpi, 1e-12) && got.spend.every((v, i) => within(v, span.spend[i], 1e-12)));
    same(got.baseline, span.baseline, (v) => v, `span ${j}`);
    got.channels.forEach((c, i) => {
      for (const key of ["contribution", "activity", "roi", "share"]) same(c[key], span[key], (v) => v[i], `span ${j} ${key} ${i}`);
    });
  });

  for (const { first, periods, geos } of golden.per_geo) {
    glue.geoResults(engine, geos.length, C, { first, periods }).forEach((got, g) => {
      const label = `geo ${g} from ${first}`;
      assert.ok(within(got.kpi, geos[g].kpi, 1e-12) && got.own.length === 0, label);
      same(got.baseline, geos[g].baseline, (v) => v, label);
      got.channels.forEach((c, i) => {
        assert.ok(within(c.spend, geos[g].spend[i], 1e-12) && within(c.above, geos[g].above[i], 0), label);
        assert.equal(c.cap, geos[g].cap[i], label);
        for (const key of ["contribution", "activity", "roi"]) same(c[key], geos[g][key], (v) => v[i], `${label} ${key} ${i}`);
      });
    });
  }

  for (const set of golden.period_sets) {
    glue.periodCurves(engine, set.periods, golden.period_multipliers).forEach((got, j) => {
      const curve = set.channels[j];
      assert.equal(got.channel, curve.channel);
      assert.ok(within(got.spend, curve.spend, 1e-12) && within(got.boundary, curve.boundary, 1e-12));
      got.curve.forEach((s, k) => same(s, curve.curve, (v) => v[k], `${set.name} curve`));
      got.marginal.forEach((s, k) => same(s, curve.marginal, (v) => v[k], `${set.name} marginal`));
    });
    const trial = glue.periodTrial(engine, set.periods, set.trial.multipliers);
    trial.channels.forEach((got, j) => {
      for (const key of ["curve", "change", "marginal"]) same(got[key], set.trial.channels[j][key], (v) => v, `${set.name} trial ${key}`);
    });
    same(trial.total, set.trial.total, (v) => v, `${set.name} trial`);
  }

  for (const want of golden.reallocation) {
    const got = glue.reallocate(engine, C, { budget: want.budget_asked, lower: want.lower, upper: want.upper });
    assert.deepEqual(got.channels.map((c) => c.steps), want.steps_taken);
    got.channels.forEach((c, i) => {
      assert.ok(within(c.spendAfter, want.spend_after[i], 1e-12));
      for (const key of ["contributionBefore", "contributionAfter", "roiAfter"]) same(c[key], want[snake(key)], (v) => v[i], `${want.name} ${key} ${i}`);
    });
    same(got.uplift, want.uplift, (v) => v, `${want.name} uplift`);
  }

  const fit = glue.fit(engine, T);
  fit.fitted.forEach((v, t) => assert.ok(within(v, golden.fit.fitted[t], 1e-10)));
  for (const key of ["r2", "mape", "wmape"]) assert.ok(within(fit.metrics[key], golden.fit.in_sample[key], 1e-10), key);
});

test("a plan of a geo model is the country's: the forecasts of geo_results.json, and what is refused", () => {
  const { golden, C, K } = poolGeo();
  const columns = (rows) => Array.from({ length: C }, (_, i) => rows.map((row) => row[i]));
  const planOf = (want) => ({ horizon: want.media.length, controls: want.controls_future, media: columns(want.media), frequency: columns(want.frequency) });
  for (const want of golden.forecast) {
    const got = glue.forecast(engine, K, C, { ...planOf(want), noiseSeed: want.noise_seed });
    assert.deepEqual(got.assumed, want.controls_future.map((_, k) => want.assumed.includes(k)));
    const same = (s, key, at) => assert.ok(closeSummary(s, want[key], at, 1e-10), `${want.name} ${key}`);
    got.baseline.forEach((s, h) => same(s, "baseline", (v) => v[h]));
    got.contributions.forEach((series, i) => series.forEach((s, h) => same(s, "contributions", (v) => v[h][i])));
    got.expected.forEach((s, h) => same(s, "expected", (v) => v[h]));
    got.channelTotals.forEach((s, i) => same(s, "channel_totals", (v) => v[i]));
    same(got.uplift, "uplift", (v) => v);
    same(got.expectedTotal, "expected_total", (v) => v);
    if (want.noise_seed === null) assert.equal(got.predicted, null);
    else {
      got.predicted.forEach((s, h) => same(s, "predicted", (v) => v[h]));
      same(got.predictedTotal, "predicted_total", (v) => v);
    }
  }
  const plan = planOf(golden.forecast[0]);
  const H = plan.horizon;
  // A control with a series per geo cannot be planned for the country (geo_small's first control).
  assert.throws(() => glue.forecast(engine, K, C, { ...plan, controls: [new Array(H).fill(15), null] }), { code: "plan" });
  // The evaluation of an event is of a national model.
  assert.throws(() => glue.eventEffect(engine, K, C, { ...plan, actual: new Array(H).fill(1), segments: [{ first: 0, days: H }], seed: 1 }), { code: "input" });
});

test("a next move of a geo model takes a plan per geo: that of geo_results.json within 1e-9, at most medium", () => {
  const { d, golden, C, K } = poolGeo();
  const { cases, controls_future: controls, frequency, future_base } = golden.next_move;
  const rows = d.media.map((m) => glue.rowsOf(m).length);
  const plan = { horizon: future_base.length, controls, media: cases[0].media, frequency, seed: 1 };
  for (const { media, ratio } of cases) {
    const got = glue.nextMove(engine, K, C, { ...plan, media }, 0, rows);
    got.ratio.forEach((r, i) => assert.ok(within(r, ratio[i], 1e-9)));
    assert.deepEqual([got.effectiveDraws, got.draws, got.flags, got.cap, got.directRatio], [NaN, golden.draws.length, ["several_geos"], "medium", null]);
  }
  const [first, ...rest] = plan.media;
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: [first.slice(1), ...rest] }, 0, rows), RangeError);
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: rest }, 0, rows), RangeError);
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: [first.map((row) => row.map(() => -1)), ...rest] }, 0, rows), { code: "plan" });
  // A plan of the country, and one too long to hold.
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: plan.media.map(nationalSeries) }), { code: "input" });
  writeInput(engine, [0]);
  assert.equal(engine.mmm_next_move(2 ** 31 - 1, 0, 0), ERROR_INPUT);
  // Its input has the layout, but its geos and periods are more than MAX_GEO_PLAN.
  const H = Math.floor(glue.limits(engine).maxGeoPlan / d.population.length) + 1;
  const long = (series) => series && (glue.isPerGeo(series) ? series : [series]).map(() => new Array(H).fill(1));
  const flat = (series) => series && (glue.isPerGeo(series) ? long(series) : long(series)[0]);
  const tooLong = { ...plan, horizon: H, controls: controls.map(() => null), media: plan.media.map(flat), frequency: frequency.map(flat) };
  assert.throws(() => glue.nextMove(engine, K, C, tooLong, 0, rows), { code: "input" });
});

test("the held-out periods of geo_results.json from what each geo had in them, within 1e-10", () => {
  const { d, model } = geoSmall();
  const { holdout } = readGolden("geo_results.json").geo_small.fit;
  const n = model.kpi[0].length - holdout.length;
  const cut = (series, from, to) => (series === null ? null : glue.isPerGeo(series) ? series.map((row) => row.slice(from, to)) : series.slice(from, to));
  const part = (from, to) => ({
    ...model,
    kpi: cut(model.kpi, from, to),
    controls: model.controls.map((x) => cut(x, from, to)),
    channels: model.channels.map((c) => ({ ...c, spend: cut(c.spend, from, to), media: cut(c.media, from, to), frequency: cut(c.frequency, from, to) })),
  });
  glue.build(engine, part(0, n));
  writeInput(engine, holdout.draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
  const actual = part(n);
  glue.heldOut(engine, actual).forEach((v, h) => assert.ok(within(v, holdout.fitted[h], 1e-10), `period ${h}`));
  assert.throws(() => glue.heldOut(engine, { ...actual, controls: [d.controls[0].map((row) => row.slice(0, 3))] }), RangeError);
});

test("a control of a geo model that is a mean is averaged by population where the labels read it", () => {
  const { model } = geoSmall();
  const country = nationalSeries(model.kpi);
  const people = model.population.reduce((a, b) => a + b, 0);
  // Per geo the KPI of the country but for noise that cancels in the average by population, not in the sum.
  const noise = country.map((v, t) => (t % 3 === 0 ? 5 : -2) * v);
  const [first, second] = model.population;
  const own = model.population.map((_, g) => country.map((v, t) => v + (g === 0 ? noise[t] / first : g === 1 ? -noise[t] / second : 0) * people));
  const found = (options) => {
    const n = glue.build(engine, { ...model, controls: [own], ...options });
    const chains = [{ draws: new Float64Array(4 * n), divergent: 0 }];
    return glue.summarise(engine, chains, [1], country.length, model.channels.length).run.kpiLikeControls;
  };
  assert.deepEqual(found({ controlsMean: [true] }), [0]);
  assert.deepEqual(found({}), []);
  assert.throws(() => glue.build(engine, { ...model, controlsPerCapita: [true], controlsMean: [true] }), RangeError);
});

test("a geo model runs from its series to its summary, whose reliability reads the country's series and what the geos add", () => {
  const { d, model } = geoSmall();
  const T = d.kpi[0].length;
  const C = d.channels.length;
  const flagged = { ...model, channels: model.channels.map((c, i) => ({ ...c, flags: i === 0 ? ["no_search_volume"] : [] })) };
  const n = glue.build(engine, flagged);
  const settings = { seed: 20261222, warmup: 20, draws: 6, targetAccept: 0.9 };
  const chains = [0, 1].map((chain) => glue.chain(engine, { ...settings, chain }));
  const found = glue.summarise(engine, chains, [1], T, C);
  // Each mean over the draws: baseline plus contributions is the fit, and a channel's periods add up.
  const { fitted } = glue.fit(engine, T);
  for (let t = 0; t < T; t++) {
    const sum = found.contributions.reduce((v, series) => v + series[t].mean, found.baseline[t].mean);
    assert.ok(within(fitted[t], sum, 1e-12));
  }
  found.channels.forEach((c, i) => {
    const total = found.contributions[i].reduce((v, s) => v + s.mean, 0);
    assert.ok(within(c.contribution.mean, total, 1e-12) && within(c.responseCurve[0].mean, total, 1e-12));
    // The ROI is the draws' first coordinates, exp(log_roi).
    const rois = chains.flatMap(({ draws }) => Array.from({ length: settings.draws }, (_, k) => Math.exp(draws[k * n + i])));
    assert.ok(within(c.roi.mean, rois.reduce((a, b) => a + b) / rois.length, 1e-12));
  });

  // The points of each channel, those of the country for the national one, and the run's the most.
  const golden = readGolden("geo_results.json").geo_small.data_flags;
  found.channels.forEach((c, i) => assert.ok(within(c.reliability.pointsPerEffect, golden.channels[i].points_per_effect, 1e-9)));
  const columns = model.config.nKnots + 2 * model.config.fourierOrder + d.controls.length;
  assert.equal(found.channels[2].reliability.pointsPerEffect, T / (C + columns));
  assert.equal(found.run.pointsPerEffect, Math.max(...found.channels.map((c) => c.reliability.pointsPerEffect)));
  assert.equal(found.run.dataLevel, golden.data_level);
  assert.deepEqual(found.channels.map((c) => c.reliability.flags.includes("no_geo_variation")), [false, false, true]);
  assert.equal(found.run.draws, 2 * settings.draws);
  const kpi = nationalSeries(d.kpi);
  const kpiLike = glue.controlCorrelations(engine, kpi, d.controls.map(nationalSeries)).flatMap((c, k) => (c.kpiLike ? [k] : []));
  assert.deepEqual(found.run.kpiLikeControls, kpiLike);
  // The rules of the inputs, read by a national model of the country's series.
  const country = { ...flagged, kpi, controls: d.controls.map(nationalSeries) };
  country.channels = flagged.channels.map((c) => ({ ...c, spend: nationalSeries(c.spend), media: nationalSeries(c.media), frequency: null }));
  const p = glue.build(engine, country);
  const national = glue.summarise(engine, [{ draws: new Float64Array(4 * p), divergent: 0 }], [1], T, C);
  const fromInputs = ["few_active_periods", "low_variation", "collinear", "no_search_volume", "seasonal_overlap", "season_unchecked"];
  found.channels.forEach(({ reliability: got }, i) => {
    const want = national.channels[i].reliability;
    for (const key of ["activePeriods", "variation", "maxCorrelation", "maxCorrelationWith"]) assert.equal(got[key], want[key], `${key} ${i}`);
    const kept = (flags) => flags.filter((f) => fromInputs.includes(f));
    assert.deepEqual(kept(got.flags), kept(want.flags));
    // Twelve draws have not converged, which makes any label low.
    assert.ok(got.flags.includes("not_converged") && got.label === "low");
  });
  assert.ok(found.channels[0].reliability.flags.includes("no_search_volume"));
});

test("the exports after a run refuse a geo model's inputs of the wrong length, and a model that is gone", () => {
  const { d, golden, n, T, C } = poolGeo();
  // Draws of another length, or of another number than the chain pooled before.
  writeInput(engine, golden.draws.flat().slice(1));
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, golden.draws[0]);
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, golden.draws.flat());
  assert.equal(engine.mmm_pool_chain(-1), ERROR_INPUT);
  // The layers need the summary's labels, and one group per channel.
  writeInput(engine, new Array(C).fill(-1));
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
  glue.summarise(engine, [], [1], T, C);
  writeInput(engine, new Array(C + 1).fill(-1));
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
  // A span and a set count the periods of a geo, not the values of every geo.
  assert.throws(() => glue.spans(engine, C, [{ first: T, periods: 1 }]), { code: "plan" });
  assert.throws(() => glue.geoResults(engine, d.population.length, C, { first: T, periods: 1 }), { code: "plan" });
  for (const span of [{ first: 0.5, periods: 1 }, { first: 0, periods: NaN }]) assert.throws(() => glue.geoResults(engine, d.population.length, C, span), RangeError);
  assert.throws(() => glue.periodCurves(engine, [T], [1]), { code: "plan" });
  assert.throws(() => glue.periodTrial(engine, [0], new Array(C + 1).fill(1)), { code: "input" });
  writeInput(engine, new Array(2 * C - 1).fill(1));
  assert.equal(engine.mmm_reallocate(NaN, 10, -1), ERROR_INPUT);
  writeInput(engine, new Array(5).fill(0));
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  assert.equal(n, golden.draws[0].length);
  // A series pushed after the build drops the model and its draws.
  writeInput(engine, d.population);
  assert.equal(engine.mmm_set_population(), d.population.length);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_summarise(), ERROR_INPUT);
  assert.equal(engine.mmm_fit(), ERROR_INPUT);
});

test("a geo dataset's inputs are checked against its geos and periods, and its data errors have their codes", () => {
  const { model } = geoSmall();
  const G = model.kpi.length;
  const T = model.kpi[0].length;
  const kpi = model.kpi.flatMap((row) => row);
  const priors = call(engine, "mmm_default_priors", [], 0);
  const c = FIXTURE;
  const buildPushed = () =>
    engine.mmm_build(c.nKnots, c.fourierOrder, c.period, c.maxLag, c.seasonSd, c.seasonPower, c.groupRho, -1, 1);
  // More than MAX_GEOS, none, or rows that do not divide the input are refused, and no KPI at all.
  writeInput(engine, kpi);
  assert.equal(engine.mmm_set_kpi(51), ERROR_INPUT);
  assert.equal(engine.mmm_set_kpi(0), ERROR_INPUT);
  assert.equal(engine.mmm_set_kpi(-1), ERROR_INPUT);
  writeInput(engine, kpi.slice(1));
  assert.equal(engine.mmm_set_kpi(G), ERROR_INPUT);
  writeInput(engine, []);
  assert.equal(engine.mmm_set_kpi(1), ERROR_INPUT);
  // Nothing is taken before a geo KPI, nor a population for a national one: a geo model has 2 geos.
  writeInput(engine, model.population);
  assert.equal(engine.mmm_set_population(), ERROR_INPUT);
  writeInput(engine, kpi.slice(0, T));
  assert.equal(engine.mmm_set_kpi(1), T);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_set_population(), ERROR_INPUT);
  const only = (series) => (glue.isPerGeo(series) ? series.slice(0, 1) : series);
  const oneGeo = {
    ...model,
    kpi: only(model.kpi),
    population: [1],
    controls: model.controls.map(only),
    channels: model.channels.map((c) => ({ ...c, spend: only(c.spend), media: only(c.media), frequency: only(c.frequency) })),
  };
  assert.throws(() => glue.build(engine, oneGeo), (e) => e.code === "input");
  writeInput(engine, kpi);
  assert.equal(engine.mmm_set_kpi(G), T);
  writeInput(engine, model.population.slice(1));
  assert.equal(engine.mmm_set_population(), ERROR_INPUT);
  // A control or channel of the length of the other kind, or a national flag not 0 or 1.
  writeInput(engine, kpi);
  assert.equal(engine.mmm_push_control(1, 0), ERROR_INPUT);
  writeInput(engine, kpi.slice(0, T));
  assert.equal(engine.mmm_push_control(0, 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_control(2, 0), ERROR_INPUT);
  const spend = model.channels[0].spend.flatMap((row) => Array.from(row));
  const perGeo = [...priors, ...spend, ...spend, ...spend.map(() => 0)];
  const national = [...priors, ...spend.slice(0, T), ...spend.slice(0, T), ...spend.slice(0, T).map(() => 0)];
  const pushed = (values, variable, isNational) => {
    writeInput(engine, values);
    return engine.mmm_push_channel(variable, 0, 0, isNational, 0);
  };
  assert.equal(pushed(perGeo, 0, 1), ERROR_INPUT);
  assert.equal(pushed(national, 0, 0), ERROR_INPUT);
  assert.equal(pushed(perGeo, 0, 2), ERROR_INPUT);
  assert.equal(pushed(perGeo, 3, 0), ERROR_INPUT);
  assert.equal(pushed(perGeo, 0, 0), 1);
  // No population yet, then one that is not positive.
  assert.equal(buildPushed(), ERROR_INPUT);
  writeInput(engine, [...model.population.slice(1), -1]);
  assert.equal(engine.mmm_set_population(), G);
  assert.equal(buildPushed(), ERROR_DATA);
  writeInput(engine, model.population);
  assert.equal(engine.mmm_set_population(), G);
  assert.ok(buildPushed() > 0);
  // The glue refuses a channel whose series are not all national or all per geo, or rows of another length.
  const mixed = { ...model, channels: [{ ...model.channels[0], media: model.channels[2].spend }] };
  assert.throws(() => glue.build(engine, mixed), RangeError);
  const short = { ...model, controls: [model.controls[0].map((row) => row.slice(1))] };
  assert.throws(() => glue.build(engine, short), RangeError);
  // A national KPI starts a new dataset and forgets the geo one.
  writeInput(engine, dataset.kpi);
  assert.equal(engine.mmm_set_kpi(1), dataset.kpi.length);
  assert.equal(engine.mmm_quick(), ERROR_INPUT);
  // It takes no series per geo, whatever its length.
  assert.equal(pushed(perGeo, 0, 0), ERROR_INPUT);
  writeInput(engine, dataset.kpi);
  assert.equal(engine.mmm_push_control(0, 0), ERROR_INPUT);
});

test("a control is per capita only with a series per geo", () => {
  const { model } = withHistory("geo_small");
  const refused = (controlsPerCapita) => {
    assert.throws(() => glue.build(engine, { ...model, controlsPerCapita }), (e) => e.code === "national_per_capita");
  };
  refused([false, true]);
  refused([true, true]);
  const quickWith = (controlsPerCapita) => {
    glue.build(engine, { ...model, controlsPerCapita });
    return glue.quick(engine);
  };
  assert.deepEqual(quickWith(undefined), quickWith([false, false]));
  assert.notDeepEqual(quickWith([true]), quickWith([false]));
  const kpi = model.kpi.flat();
  writeInput(engine, kpi);
  engine.mmm_set_kpi(model.kpi.length);
  writeInput(engine, kpi);
  assert.equal(engine.mmm_push_control(0, 3), ERROR_INPUT);
});
