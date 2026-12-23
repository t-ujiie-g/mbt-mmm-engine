// The progress of a run of the sampler, given to every iterator that asks for it.
import type { Progress } from "./types.ts";

/** The transitions each chain has made: iterate it for each change until the run ends, as often as wanted at once. */
export class RunProgress implements AsyncIterable<Progress> {
  #done: number[];
  #total: number;
  #version = 0;
  #finished = false;
  #waiting: (() => void)[] = [];

  /** `chains` chains of `total` transitions each. */
  constructor(chains: number, total: number) {
    this.#done = new Array<number>(chains).fill(0);
    this.#total = total;
  }

  /** Chain `chain` has made `done` transitions. */
  update(chain: number, done: number): void {
    this.#done[chain] = done;
    this.#wake();
  }

  /** The run has ended: every iterator gives the last progress it has not given, then ends. */
  finish(): void {
    this.#finished = true;
    this.#wake();
  }

  #wake(): void {
    this.#version++;
    const waiting = this.#waiting;
    this.#waiting = [];
    waiting.forEach((resolve) => resolve());
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<Progress, void, void> {
    let seen = -1;
    while (true) {
      if (this.#version !== seen) {
        seen = this.#version;
        yield { done: [...this.#done], total: this.#total };
      } else if (this.#finished) {
        return;
      } else {
        await new Promise<void>((resolve) => this.#waiting.push(resolve));
      }
    }
  }
}
