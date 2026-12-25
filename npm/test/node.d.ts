// What the tests use of Node, without its types: the package has no dependency for them.
declare module "node:assert/strict";
declare module "node:fs";
declare module "node:test";
declare const process: { cwd(): string; env: Record<string, string | undefined> };
