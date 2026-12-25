#!/usr/bin/env bash
# scripts/setup.sh [--no-browser] [--all-browsers] [--python] [--npm-only]: prepares a fresh Linux x86_64 machine,
# or another that has the pinned MoonBit; safe to run again. --all-browsers adds Firefox and WebKit, --python the
# .venv of bench/reference/; --npm-only takes what npm/ is built with alone, and runs no install script of it.
set -euo pipefail
cd "$(dirname "$0")/.."
browser=1 all_browsers=0 python=0 dirs="npm bench" npm_flags=""
for a in "$@"; do
  case "$a" in
    --no-browser) browser=0 ;;
    --all-browsers) all_browsers=1 ;;
    --python) python=1 ;;
    --npm-only) browser=0 dirs=npm npm_flags=--ignore-scripts ;;
    *) echo "unknown option $a" >&2; exit 2 ;;
  esac
done
# A PYTHON the user names is used or refused, never replaced by another interpreter.
if [ "$python" = 1 ] && [ -n "${PYTHON:-}" ]; then
  if ! command -v "$PYTHON" >/dev/null 2>&1; then
    echo "setup: PYTHON=$PYTHON was not found" >&2
    exit 1
  fi
  if ! "$PYTHON" -c "import ssl, venv" >/dev/null 2>&1; then
    echo "setup: PYTHON=$PYTHON lacks the ssl or venv module" >&2
    exit 1
  fi
fi
# shellcheck source=toolchain.env
source scripts/toolchain.env

moon_home="$HOME/.moon"
want="${MOONBIT_VERSION/\%2B/+}"
if ! "$moon_home/bin/moonc" -v 2>/dev/null | grep -qF "${want%%+*}"; then
  if [ "$(uname -sm)" != "Linux x86_64" ]; then
    echo "setup: install MoonBit $want first (https://www.moonbitlang.com/download): this script installs it on Linux x86_64 only" >&2
    exit 1
  fi
  tmp=$(mktemp -d)
  base=https://cli.moonbitlang.com
  curl -fsSL -o "$tmp/moonbit.tar.gz" "$base/binaries/$MOONBIT_VERSION/moonbit-linux-x86_64.tar.gz"
  curl -fsSL -o "$tmp/core.tar.gz" "$base/cores/core-$MOONBIT_VERSION.tar.gz"
  echo "$MOONBIT_SHA256  $tmp/moonbit.tar.gz" | sha256sum -c -
  echo "$MOONBIT_CORE_SHA256  $tmp/core.tar.gz" | sha256sum -c -
  rm -rf "$moon_home/bin" "$moon_home/lib/core"
  mkdir -p "$moon_home/lib"
  tar xf "$tmp/moonbit.tar.gz" -C "$moon_home"
  find "$moon_home/bin" -type f -exec chmod +x {} +
  tar xf "$tmp/core.tar.gz" -C "$moon_home/lib"
  PATH="$moon_home/bin:$PATH" moon -C "$moon_home/lib/core" bundle --warn-list -a --all
  PATH="$moon_home/bin:$PATH" moon -C "$moon_home/lib/core" bundle --warn-list -a --target wasm-gc --quiet
  rm -rf "$tmp"
fi
export PATH="$moon_home/bin:$PATH"
# Later shells find moon: through /usr/local/bin when it is writable (a root setup script),
# else through a Claude Code session's env file.
if [ -w /usr/local/bin ]; then
  for f in "$moon_home"/bin/*; do ln -sf "$f" /usr/local/bin/; done
elif [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  echo "export PATH=\"$moon_home/bin:\$PATH\"" >> "$CLAUDE_ENV_FILE"
fi
moon version --all
moon update

for dir in $dirs; do
  if [ ! -d "$dir/node_modules" ] || [ "$dir/package-lock.json" -nt "$dir/node_modules" ]; then
    # shellcheck disable=SC2086
    npm ci --prefix "$dir" --no-audit --no-fund $npm_flags
  fi
done
if [ "$browser" = 1 ]; then
  browsers=chromium
  [ "$all_browsers" = 1 ] && browsers="chromium firefox webkit"
  # shellcheck disable=SC2086
  (cd bench && npx playwright install --with-deps $browsers)
fi
# The Python reference: only to regenerate goldens (docs/dev/COMMANDS.md); CI runs its numpy part.
if [ "$python" = 1 ]; then
  # pip needs the ssl module, which a python3 built without OpenSSL lacks: without a PYTHON
  # (checked above), take the first that has it.
  py="${PYTHON:-}"
  if [ -z "$py" ]; then
    for candidate in python3 python3.13 python3.14 python3.12; do
      if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c "import ssl, venv" >/dev/null 2>&1; then
        py="$candidate"
        break
      fi
    done
  fi
  if [ -z "$py" ]; then
    echo "setup: no python3 with the ssl and venv modules; set PYTHON to one" >&2
    exit 1
  fi
  "$py" -m venv .venv
  .venv/bin/pip install --quiet -r bench/reference/requirements.txt
  .venv/bin/python -c "import numpy, scipy, pymc, arviz"
fi
echo "setup: done"
