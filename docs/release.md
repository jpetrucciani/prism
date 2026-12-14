# prism release process

This repository releases automatically from GitHub Actions whenever `Cargo.toml` is bumped on `main`.

## Automatic version tags

Bumping `version` in `Cargo.toml` and pushing/merging to `main` is the single release trigger (`.github/workflows/release.yml`):

1. **`check` job:** Reads `package.version` from `Cargo.toml` and queries `git ls-remote --tags origin "refs/tags/v<version>"`. If `v<version>` already exists on `origin` (normal non-release commits on `main`), the workflow exits cleanly without building. Otherwise it verifies that `CHANGELOG.md` has a non-empty `## [<version>]` section (Keep a Changelog 1.1.0 format) before continuing.
2. **`release-gates` job:** Runs formatting, strict Clippy, locked tests, TLA+ formal verification (`./scripts/verify-tla.sh`), release smoke checks, and the local performance smoke matrix.
3. **`build` matrix job:** Builds statically linked Linux musl binaries (`x86_64`, `aarch64`), macOS Apple Silicon (`aarch64-apple-darwin`), and Windows (`x86_64-pc-windows-msvc`), verifies static musl linkage (`ldd`), smoke-tests every binary, and bundles shell completions (`bash`, `zsh`, `fish`), `LICENSE`, `README.md`, and `CHANGELOG.md`.
4. **`release` job:** Generates sorted `SHA256SUMS.txt`, extracts the `## [<version>]` section from `CHANGELOG.md` as release notes, and atomically creates the `v<version>` tag and GitHub Release via `softprops/action-gh-release@v2` using the built-in `GITHUB_TOKEN` (no PAT required).

Because tag creation happens only after all platform builds succeed, a failed build never leaves behind a broken or orphaned tag. Manual `workflow_dispatch` also supports `force: true` to rebuild and update an existing tag's release assets.

When cutting a release, update all three atomically in one commit/PR:

1. `version = "X.Y.Z"` in `Cargo.toml`
2. `Cargo.lock` (via `cargo check` so `--locked` CI builds pass)
3. `## [X.Y.Z] - YYYY-MM-DD` in `CHANGELOG.md` (checked on PRs by `ci.yml`'s `release-readiness` job)

## Release gates

Before publishing artifacts, the workflow runs:

```sh
cargo fmt --check
cargo clippy --all --benches --tests --examples --all-features -- -D warnings
cargo test --locked --all-features
./scripts/verify-tla.sh
cargo build --release --locked --all-features
python3 scripts/release_smoke.py --bin target/release/prism
python3 scripts/perf_matrix.py --build --iterations 5 --warmups 1 --output target/perf-release-smoke.md
```

The performance smoke report is uploaded as a workflow artifact. It is a broad smoke matrix, not a deep benchmark run.

## Release artifacts

The release build matrix attaches:

| Artifact                                                            | Target                       | Notes                                                                 |
| ------------------------------------------------------------------- | ---------------------------- | --------------------------------------------------------------------- |
| `prism-v<ver>-x86_64-unknown-linux-musl.tar.gz`                     | `x86_64-unknown-linux-musl`  | Static Linux archive with completions + docs, `ldd` & smoke verified. |
| `prism-v<ver>-aarch64-unknown-linux-musl.tar.gz`                    | `aarch64-unknown-linux-musl` | Static Linux ARM64 archive, native `ubuntu-24.04-arm` smoke verified. |
| `prism-v<ver>-aarch64-apple-darwin.tar.gz`                          | `aarch64-apple-darwin`       | macOS Apple Silicon archive, smoke verified.                          |
| `prism-v<ver>-x86_64-pc-windows-msvc.zip`                           | `x86_64-pc-windows-msvc`     | Windows archive, smoke verified.                                      |
| `prism-x86_64-linux`, `prism-aarch64-linux`, `prism-aarch64-darwin` | standalone binaries          | Direct executable binaries for Nix / script consumers.                |
| `SHA256SUMS.txt`                                                    | all release files            | Sorted SHA-256 checksums generated on Ubuntu.                         |

Release notes are extracted directly from the matching `## [<version>]` section in `CHANGELOG.md`.

## Local release smoke

After building a release binary locally:

```sh
cargo build --release --locked --all-features
python3 scripts/release_smoke.py --bin target/release/prism
```

Inside the Nix shell, the wrapper is available as:

```sh
release_smoke --bin target/release/prism
```
