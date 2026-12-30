// The layers of an analysis (MODEL.md "Layers"): a run of the media and a run of their groups,
// read together. The rules are MODEL.md's; nothing here computes over draws.
import { isGeoModel, isPerGeo, mapRows, rowsOf, sumOfSeries } from "./geo.ts";
import { sameNames } from "./model.ts";
import type { AnyModel, Flag, GeoModelChannel, GeoModelMediator, GeoSeries, Level, NextMove, Results, Summary } from "./types.ts";
import { LEVELS, NATIONAL_ONLY } from "./names.ts";

/** Which group each channel of a model of the media belongs to, and the groups' names. */
export interface Grouping {
  /** The group of each channel, by its number in `names`; -1 for a channel in no group. */
  groupOf: number[];
  names: string[];
}

/** A medium read across the two runs: its own label, and its label under its group's. */
export interface LayeredMedium {
  name: string;
  /** Its group's number, -1 for none. */
  group: number;
  roi: Summary;
  /** The lower of its own label and its group's. */
  label: Level;
  ownLabel: Level;
  flags: Flag[];
  /** The other medium of its group it trades off with, -1 for none, and their correlation. */
  partner: number;
  correlation: number;
}

/** A group: its run's ROI and label, and the pooled ROI of its media in the run of the media. */
export interface LayeredGroup {
  name: string;
  roi: Summary;
  label: Level;
  flags: Flag[];
  mediaRoi: Summary;
  /** Whether two of its media trade off: then `mediaRoi` is what the media run can say of them. */
  tradesOff: boolean;
}

/** The three layers of an analysis. */
export interface Layered {
  /** All advertising, from the run of the groups. */
  all: { roi: Summary; label: Level };
  groups: LayeredGroup[];
  media: LayeredMedium[];
}

/** The lower of two labels. */
export const lower = (a: Level, b: Level): Level => LEVELS[Math.max(LEVELS.indexOf(a), LEVELS.indexOf(b))];

/** The lowest of `labels`, null for none. */
export const lowest = (labels: Level[]): Level | null => (labels.length > 0 ? labels.reduce(lower) : null);

/**
 * The label of a channel's next move (MODEL.md "Next move"): its own label, or its label across
 * the layers when there are layers, lowered to the highest the next move allows.
 */
export function nextMoveLabel(label: Level, move: Pick<NextMove, "cap">): Level {
  return lower(label, move.cap);
}

function check(grouping: Grouping, channels: number): void {
  const { groupOf, names } = grouping;
  if (groupOf.length !== channels) throw new RangeError("layers: one group per channel");
  groupOf.forEach((g) => {
    if (!Number.isInteger(g) || g < -1 || g >= names.length) throw new RangeError("layers: a group is a number of `names`, or -1");
  });
  names.forEach((_, g) => {
    if (!groupOf.includes(g)) throw new RangeError("layers: every group has a channel");
  });
}

/**
 * The model of the media with each channel given its group, for its run (`Engine.sample`). The
 * groups are its own: a channel in no group keeps none.
 */
export function mediaModel<M extends AnyModel>(model: M, grouping: Grouping): M {
  check(grouping, model.channels.length);
  return { ...model, channels: model.channels.map((c, i) => (grouping.groupOf[i] < 0 ? withoutGroup(c) : { ...c, group: grouping.groupOf[i] })) };
}

function withoutGroup(c: GeoModelChannel): GeoModelChannel {
  const { group: _, ...rest } = c;
  return rest;
}

/** Whether the variable of `c` is its spend. */
function isSpendChannel(c: GeoModelChannel): boolean {
  if (c.variable !== "media" || isPerGeo(c.media) !== isPerGeo(c.spend)) return false;
  const spend = rowsOf(c.spend);
  return rowsOf(c.media).every((row, g) => Array.from(row).every((x, t) => x === spend[g][t]));
}

/**
 * The media before the KPI of a group (MODEL.md "Layers"): that of its media whose variable is
 * their spend, summed with zeros for the others and in front of a shorter one; empty without any.
 */
function groupHistory(members: GeoModelChannel[], population: number[]): GeoSeries {
  const histories = members.map((m) => rowsOf((isSpendChannel(m) && m.mediaHistory) || []));
  const longest = Math.max(...histories.flatMap((rows) => rows.map((row) => row.length)));
  if (longest === 0) return [];
  const filled = (row: ArrayLike<number> = []) => [...new Array<number>(longest - row.length).fill(0), ...Array.from(row)];
  const series = members.map((m, i) => (isPerGeo(m.spend) ? m.spend.map((_, g) => filled(histories[i][g])) : filled(histories[i][0])));
  return sumOfSeries(series, population);
}

/**
 * The model of the groups (MODEL.md "Layers"): one channel per group, its spend and variable the sum of its
 * media's spend (in each geo, for a geo model), then the channels in no group. A group takes its media's input
 * flags and the default priors: make the prior of a count KPI again (`Engine.paidTotalPrior`).
 */
export function groupModel<M extends AnyModel>(model: M, grouping: Grouping): M {
  check(grouping, model.channels.length);
  const channels: GeoModelChannel[] = model.channels;
  const population = isGeoModel(model) ? model.population : [];
  const inGroup = grouping.names.map((_, g) => channels.flatMap((_, i) => (grouping.groupOf[i] === g ? [i] : [])));
  const alone = channels.flatMap((_, i) => (grouping.groupOf[i] < 0 ? [i] : []));
  const groups = inGroup.map((members, g) => groupChannel(grouping.names[g], members.map((i) => channels[i]), population));
  const mediators = (model.mediators ?? []).map((m: GeoModelMediator) => groupMediator(m, channels, inGroup, alone, grouping.names, population));
  return { ...model, channels: [...groups, ...alone.map((i) => withoutGroup(channels[i]))], ...(mediators.length > 0 ? { mediators } : {}) };
}

/** The channel of a group of `members`. */
function groupChannel(name: string, members: GeoModelChannel[], population: number[]): GeoModelChannel {
  const spend = sumOfSeries(members.map((m) => m.spend), population);
  const flags = [...new Set(members.flatMap((m) => m.flags ?? []))].filter((flag) => flag !== NATIONAL_ONLY || !isPerGeo(spend));
  const mediaHistory = groupHistory(members, population);
  return { name, variable: "media", effect: "roi", spend, media: mapRows(spend, (row) => Array.from(row)), mediaHistory, frequency: null, flags };
}

const hasSpend = (c: GeoModelChannel) => rowsOf(c.spend).some((row) => Array.from(row).some((x) => x > 0));

/**
 * The mediator `m` in the model of the groups: each group that has spend on media that move it does,
 * with the sum of those media alone, and so does each channel in no group that did.
 */
function groupMediator(m: GeoModelMediator, channels: GeoModelChannel[], inGroup: number[][], alone: number[], names: string[], population: number[]): GeoModelMediator {
  const moves = (i: number) => m.movedBy.includes(i);
  const moved = [
    ...inGroup.map((members, g) => ({ to: g, media: members.filter((i) => moves(i) && hasSpend(channels[i])).map((i) => channels[i]) })),
    ...alone.map((i, k) => ({ to: names.length + k, media: moves(i) ? [withoutGroup(channels[i])] : [] })),
  ].filter(({ media }) => media.length > 0);
  const movers = moved.map(({ to, media }) => (to < names.length ? groupChannel(names[to], media, population) : media[0]));
  return { ...m, movedBy: moved.map(({ to }) => to), movers };
}

/**
 * The layers from the run of `mediaModel` (`media`) and the run of `groupModel` (`groups`) of
 * the same model and grouping (MODEL.md "Layers"): all advertising from the run of the groups,
 * each medium's label held to its group's, and the trade-offs within each group.
 */
export function layered(media: Results, groups: Results, grouping: Grouping): Layered {
  check(grouping, media.channels.length);
  const G = grouping.names.length;
  const alone = media.channels.filter((_, i) => grouping.groupOf[i] < 0);
  if (!sameNames(groups.channels, [...grouping.names.map((name) => ({ name })), ...alone])) throw new RangeError("layers: the run of the groups is not of this grouping");
  const mediaLayers = media.layers;
  // The run of the media may be of another grouping than `grouping`.
  if (mediaLayers.groups.length !== G) throw new RangeError("layers: the run of the media has the layers of another grouping");
  const trading = new Set(grouping.groupOf.filter((g, i) => g >= 0 && mediaLayers.channels[i].tradesOff));
  return {
    all: groups.layers.all,
    groups: grouping.names.map((name, g) => ({
      name,
      roi: groups.channels[g].roi,
      label: groups.channels[g].reliability.label,
      flags: [...groups.channels[g].reliability.flags],
      mediaRoi: mediaLayers.groups[g],
      tradesOff: trading.has(g),
    })),
    media: media.channels.map((c, i) => {
      const g = grouping.groupOf[i];
      const t = mediaLayers.channels[i];
      const own = c.reliability.label;
      return {
        name: c.name,
        group: g,
        roi: c.roi,
        label: g < 0 ? own : lower(own, groups.channels[g].reliability.label),
        ownLabel: own,
        flags: t.tradesOff ? [...c.reliability.flags, "trades_off"] : [...c.reliability.flags],
        partner: t.tradesOff ? t.partner : -1,
        correlation: t.correlation,
      };
    }),
  };
}
