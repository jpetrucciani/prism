# Changelog

All notable changes to `prism` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.0.6] - 2026-12-14

### Added

- **TLA+ Formal Verification Suite (`everystate`)** (`tla/`, `scripts/verify-tla.sh`, `docs/VERIFICATION.md`):
  - Modeled and exhaustively verified four stateful protocols and equivalences (`ConfigAndAtomicOutput`, `ChainKeepGoing`, `TemplateRecursion`, and `StreamBatchEquivalence`) with both passing specs and mutation-kill / regression configs.
  - Added `./scripts/verify-tla.sh` and wired TLA+ checks into CI and release gates.
- **Unified Version-Bump Release & Changelog Pipeline** (`CHANGELOG.md`, `.github/workflows/release.yml`, `.github/workflows/ci.yml`, `docs/release.md`):
  - Replaced the separate `tag-version.yml` PAT flow with a single `push` to `main` release workflow that detects untagged `Cargo.toml` versions, verifies `CHANGELOG.md`, builds static musl/macOS/Windows release artifacts with bundled shell completions and `SHA256SUMS.txt`, and atomically creates the `v<version>` tag and GitHub Release.
  - Added PR `release-readiness` check in CI to enforce non-empty `CHANGELOG.md` entries for untagged `Cargo.toml` bumps.
- **Crate Safety Boundary & Build Hygiene** (`src/main.rs`, `build.rs`):
  - Enabled `#![forbid(unsafe_code)]` at crate root.
  - Added `cargo:rerun-if-env-changed` directives for `GITHUB_SHA` and `PRISM_BUILD_COMMIT` in `build.rs`.

### Fixed

- **Multi-Stage Chain `--keep-going` Propagation** (`src/main.rs`, `tla/ChainKeepGoing.tla`, `tests/cli.rs`):
  - Fixed `execute_chain` short-circuiting on stage-1 `--keep-going` errors and printing raw stage-1 partial records to stdout without running downstream stages; partial records now flow through all remaining stages while preserving all-or-nothing atomic `-o` rollback.
- **Alias Argument Injection, Recursion Cycles & Bare Dispatch** (`src/main.rs`, `tests/cli.rs`):
  - Passed positional alias arguments directly into stage 0's argv instead of re-quoting and re-splitting through `split_chain`, eliminating quote/pipe injection and splitting breakage.
  - Added unquoted backslash escaping and trailing-pipe rejection to `split_chain`.
  - Added alias cycle detection and chain depth capping (exit code `4`) to prevent stack overflow on cyclic aliases.
  - Enabled bare alias expansion when preceded by global flags (e.g., `prism --json myalias`) and replaced per-invocation `Cli::command()` construction in `is_builtin` with a static table.
- **Config Concurrency & Atomic File Safety** (`src/main.rs`, `tla/ConfigAndAtomicOutput.tla`, `tests/cli.rs`):
  - Serialized `alias add` / `alias rm` read-modify-write mutations with an advisory file lock (`File::lock`) to prevent lost updates under concurrent invocations.
  - Switched `write_atomic_file` to `create_new(true)` (`O_EXCL`) with unique per-call temp filenames, applied `--file-mode` in `--append` mode, and validated `--file-mode` upfront.
- **Datetime DST Arithmetic & Negative Positional Args** (`src/main.rs`, `tests/cli.rs`):
  - Preserved IANA timezone information (`DtZone`) across `dt` offsets so calendar (`+mo`, `+y`) and duration shifts crossing DST transitions emit the correct target offset.
  - Rejected bare `+`/`-` offsets and enabled `allow_hyphen_values` on negative positional specs for `dt`, `field`, `slice`, `seq`, and `run`.
- **Recursive Templates, Dotenv & Operator Parsing** (`src/main.rs`, `tla/TemplateRecursion.tla`, `tests/cli.rs`):
  - Fixed off-by-one `max_depth` error in `tpl --recursive` so templates resolving within `max_depth` steps succeed instead of failing with `template recursion depth exceeded`.
  - Fixed `read_dotenv` to handle `export ` prefixes, whitespace around `=`, and matching single/double quotes, and fixed `split_template_expr` to reject malformed trailing `:` operators safely.
- **Text, Sequence, Sorting, Quoting & Codec Edge Cases** (`src/main.rs`, `tests/cli.rs`):
  - Fixed `lines --sort --numeric` to use total ordering (`f64::total_cmp`) and normalize `NaN` deterministically instead of breaking sort order; removed redundant clones in `--uniq` / `--uniq-global`.
  - Fixed `squeeze --char` regex `$` capture expansion by switching to a direct literal scan and rejecting empty `--char`.
  - Fixed `seq` alphabetic overflow panic (`checked_mul`/`checked_add`), rejected empty alpha endpoints, and fixed `%` scanning in `apply_percent_d` (e.g., `100% done %03d`).
  - Fixed `slug --max 0`, multi-char `--sep` length bounds, O(N²) char counting, and ASCII/general path parity.
  - Fixed `wrap` to preserve paragraph boundaries (`\n\n`), `quote c` to emit valid C escapes (`\0`, `\xHH`), `enc csv-field -d` to preserve leading/trailing spaces, `enc punycode -d` to surface IDNA errors, `enc ascii85 -d` to support `<~...~>`, whitespace, and `'z'` zero blocks, `decode_escapes` to handle `\\`, and rejected `hash --raw --per-line`, `field 0..N`, `field -d ""`, and `rand --charset ""`.
  - Isolated `XDG_CONFIG_HOME`, `PRISM_TZ`, and `TZ` in CLI and docs-example integration tests.

## [0.0.5] - 2026-06-07

### Added

- **Initial Public CLI Surface** (`src/main.rs`, `docs/`, `tests/`, `scripts/`):
  - Record-oriented text pipeline supporting newline and `-0`/`--null` framing, `--json`, `--no-newline`, `--keep-going`, atomic `-o`/`--out`, and config `[defaults]`.
  - Generators (`dt`, `rand`, `seq`, `repeat`, `pad`), per-record transforms (`case`, `slug`, `trim`, `squeeze`, `replace`, `field`, `slice`), whole-stream transforms (`wrap`, `indent`, `dedent`, `lines`, `enc`, `hash`, `tpl`, `quote`), linear chains (`do`), aliases (`alias`, `run`, `x`), `version`, and shell `completions`.
  - Local performance matrix (`scripts/perf_matrix.py`), release smoke checks (`scripts/release_smoke.py`), and Nix development shell (`default.nix`).
