// The types of what npm/ uses of table.mjs. Values the worker passes through untouched are
// `unknown`; the npm package gives them their types.

type Exports = WebAssembly.Exports;

export const CSV_PREVIEW_ROWS: number;

export function readCsv(e: Exports, utf8: Uint8Array, delimiter?: string | null, preview?: number): { header: string[]; preview: string[][] };
export function readNumbers(e: Exports, column: number): { values: Float64Array; badCount: number; badRows: number[] };
export function dropCsv(e: Exports): void;
export function readDates(e: Exports, column: number): unknown;
export function split(e: Exports, column: number, days: number[], values: (number | null)[], groups?: [string, string][]): unknown;
export function splitValues(e: Exports, column: number, values: (number | null)[]): unknown;
export function readGeos(e: Exports, column: number): unknown;
export function splitGeos(e: Exports, column: number, geoColumn: number, days: number[], values: (number | null)[], groups?: [string, string][]): unknown;
export function prepare(e: Exports, spec: unknown): unknown;
// `geos` is empty for a national table.
export function prepareGeo(e: Exports, spec: unknown): { geos: string[]; population: number[]; table: object };
