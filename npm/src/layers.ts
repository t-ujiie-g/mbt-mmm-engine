// The layers of an analysis (MODEL.md "Layers"): a run of the media and a run of their groups,
// read together. The rules are MODEL.md's; nothing here computes over draws.
import type { Flag, Level, Model, ModelChannel, NextMove, Results, Summary } from "./types.ts";
import { LEVELS } from "./names.ts";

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

const lower = (a: Level, b: Level): Level => LEVELS[Math.max(LEVELS.indexOf(a), LEVELS.indexOf(b))];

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
export function mediaModel(model: Model, grouping: Grouping): Model {
  check(grouping, model.channels.length);
  return { ...model, channels: model.channels.map((c, i) => (grouping.groupOf[i] < 0 ? withoutGroup(c) : { ...c, group: grouping.groupOf[i] })) };
}

function withoutGroup(c: ModelChannel): ModelChannel {
  const { group: _, ...rest } = c;
  return rest;
}

/**
 * The model of the groups: one channel per group, its spend the sum of its media's in each
 * period and its variable that spend, with an ROI; a channel in no group stays as it is, after
 * the groups. Each group takes the input flags of any of its media, and the default priors: the
 * prior of a count KPI is made again for the groups' spend (`Engine.paidTotalPrior`).
 */
export function groupModel(model: Model, grouping: Grouping): Model {
  check(grouping, model.channels.length);
  const T = model.kpi.length;
  const groups: ModelChannel[] = grouping.names.map((name, g) => {
    const members = model.channels.filter((_, i) => grouping.groupOf[i] === g);
    const spend = new Array<number>(T).fill(0);
    for (const m of members) for (let t = 0; t < T; t++) spend[t] += m.spend[t];
    const flags = [...new Set(members.flatMap((m) => m.flags ?? []))];
    return { name, variable: "media", effect: "roi", spend, media: spend.slice(), frequency: null, flags };
  });
  const alone = model.channels.filter((_, i) => grouping.groupOf[i] < 0).map(withoutGroup);
  return { ...model, channels: [...groups, ...alone] };
}

/**
 * The layers from the run of `mediaModel` (`media`) and the run of `groupModel` (`groups`) of
 * the same model and grouping (MODEL.md "Layers"): all advertising from the run of the groups,
 * each medium's label held to its group's, and the trade-offs within each group.
 */
export function layered(media: Results, groups: Results, grouping: Grouping): Layered {
  check(grouping, media.channels.length);
  const G = grouping.names.length;
  if (media.layers === undefined || groups.layers === undefined) throw new RangeError("layers: a run without its layers");
  if (groups.channels.length !== G + grouping.groupOf.filter((g) => g < 0).length) throw new RangeError("layers: the run of the groups is not of this grouping");
  const mediaLayers = media.layers;
  // A run read back from storage or a file may hold layers of another grouping.
  if (mediaLayers.groups.length !== G) throw new RangeError("layers: the run of the media has the layers of another grouping");
  const trading = new Set(grouping.groupOf.filter((g, i) => g >= 0 && mediaLayers.channels[i].trades_off));
  return {
    all: groups.layers.all,
    groups: grouping.names.map((name, g) => ({
      name,
      roi: groups.channels[g].roi,
      label: groups.channels[g].reliability.label,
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
        flags: t.trades_off ? [...c.reliability.flags, "trades_off"] : [...c.reliability.flags],
        partner: t.trades_off ? t.partner : -1,
        correlation: t.correlation,
      };
    }),
  };
}
