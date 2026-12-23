import assert from "node:assert/strict";
import { test } from "node:test";
import { RunProgress } from "../src/progress.ts";

test("two iterators at once both get each change and the end", { timeout: 5000 }, async () => {
  const progress = new RunProgress(2, 10);
  const [first, second] = [progress[Symbol.asyncIterator](), progress[Symbol.asyncIterator]()];
  const both = () => Promise.all([first.next(), second.next()]);
  const given = (done: number[]) => ({ done: false, value: { done, total: 10 } });
  assert.deepEqual(await both(), [given([0, 0]), given([0, 0])]);
  // Both wait before the change comes.
  const waiting = both();
  progress.update(1, 4);
  assert.deepEqual(await waiting, [given([0, 4]), given([0, 4])]);
  const last = both();
  progress.finish();
  assert.deepEqual(await last, [given([0, 4]), given([0, 4])]);
  assert.deepEqual(await both(), new Array(2).fill({ done: true, value: undefined }));
});

test("an iterator that starts late or reads slowly gets the latest progress, and one after the run its last", async () => {
  const progress = new RunProgress(1, 3);
  const slow = progress[Symbol.asyncIterator]();
  await slow.next();
  for (const done of [1, 2, 3]) progress.update(0, done);
  assert.deepEqual((await slow.next()).value, { done: [3], total: 3 });
  progress.finish();
  const given = [];
  for await (const p of progress) given.push(p);
  assert.deepEqual(given, [{ done: [3], total: 3 }]);
});
