// The command-line options of a script: `--name value` and `--name`.

// The value after `name` as a number (or as `parse` reads it), `fallback` without it.
export function option(name, fallback, parse = Number) {
  const at = process.argv.indexOf(name);
  return at < 0 ? fallback : parse(process.argv[at + 1]);
}

export const flag = (name) => process.argv.includes(name);
