## Justfile -- nim-libvterm.
##
## Recipe taxonomy:
##   * Top-level aggregates: `build`, `test`, `lint`, `format` / `fmt`.
##   * `build` and `test` are `repro build` and `repro test`: the graph in
##     `repro.nim` compiles and runs every test file in the three `test-orc`
##     modes (orc + threads:on with -d:release, -d:debug, -d:danger). The
##     full charter matrix lives under `test-all` and the per-axis recipes
##     (`test-orc`, `test-arc`, `test-asan`, etc.), which call `nim`
##     directly -- those are what CI invokes per matrix cell.
##   * Hermetic flags (`--skipParentCfg --skipUserCfg`) are baked into
##     `nim-flags` so every invocation gets the same isolation.
##   * `--skipParentCfg` also switches off the repo-root `config.nims`, which
##     keeps every nimcache inside this checkout, so every `nim` invocation
##     below names its own `--nimcache:` under `.nimcache/`, in the same
##     layout the config uses: `.nimcache/<module dir>/<module>_<d|r|check>`.

set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

alias t := test
alias fmt := format

# Path lookups -- keep the source layout discoverable.
src-paths := "--path:src --path:tests"

# Hermetic + style checks -- applied to every nim invocation in this
# file. The vendored libvterm has its own warnings on some compilers; we
# add `-w` (suppress C warnings) to the C compile via `--passC` so they
# don't drown the test logs. zlib is no longer used by the production
# decoders (stb_image bundles its own inflater) but `tests/test_helpers.nim`
# still wraps the system libz via `zlib_ffi.nim` to *encode* PNG fixtures
# for the round-trip tests. We keep the include/link flags so test
# binaries link cleanly.
nim-flags := "--skipParentCfg --skipUserCfg --styleCheck:usages --styleCheck:error --passC:-w --passC:-I${NIM_LIBVTERM_ZLIB_INCLUDE:-/usr/include} --passL:-L${NIM_LIBVTERM_ZLIB_LIB:-/usr/lib}"

# Per-checkout nimcache (see config.nims), relative to the recipe working
# directory, which is this file's directory.  Nim's default,
# `~/.cache/nim/<module>_<d|r>`, is shared by every checkout on the machine.
# (Relative on purpose: an absolute Windows path would lose its backslashes
# in bash recipes.)
nimcache := ".nimcache"

# The ordered list of test files the direct `nim` recipes below run. A new
# test_*.nim goes here AND in `repro.nim`, which is what `just test` runs.
tests := "tests/test_libvterm_basic_hello.nim tests/test_libvterm_csi_cursor_move.nim tests/test_libvterm_sgr_color_full_palette.nim tests/test_libvterm_resize_round_trip.nim tests/test_libvterm_alternate_screen.nim tests/test_osc7_cwd.nim tests/test_osc8_hyperlink.nim tests/test_osc9_notification.nim tests/test_dec_2026_synchronized_output.nim tests/test_csi_t_window_ops.nim tests/test_csi_more_than_16_params.nim tests/test_csi_param_digit_overflow.nim tests/test_sgr_prescan_arg_cap.nim tests/test_kitty_keyboard.nim tests/test_modify_other_keys.nim tests/test_mouse_protocol.nim tests/test_mouse_tracking.nim tests/test_state_mirror_pull_after_push.nim tests/test_image_registry.nim tests/test_decode_kitty_rgba.nim tests/test_decode_sixel.nim tests/test_decode_sixel_hls.nim tests/test_decode_iterm2.nim tests/test_decode_png_rgba.nim tests/test_decode_png_rgb.nim tests/test_decode_png_invalid.nim tests/test_decode_jpeg_rgba.nim tests/test_decode_gif_rgba.nim tests/test_dcs_sixel_ingest.nim tests/test_apc_kitty_ingest.nim tests/test_apc_kitty_png_defer.nim tests/test_kitty_png_ingest.nim tests/test_iterm2_png_decode.nim tests/test_iterm2_jpeg_decode.nim tests/test_iterm2_gif_decode.nim tests/test_graphics_overlay_upgrades.nim tests/test_sgr_extended_underline.nim tests/test_sgr_underline_color.nim tests/test_wide_glyph_continuation_cell.nim tests/test_utf8_split_across_feeds.nim tests/test_sgr_split_across_feeds.nim tests/test_replies_to_queries.nim tests/test_one_nim_contributor_per_platform.nim tests/test_api_invariants.nim tests/test_gc_traced_inner_block.nim tests/test_no_leaks.nim tests/test_nimcache_is_worktree_local.nim"

# --- Default targets (per repo-requirements.md) ---

# Build: the repro graph. This library has no product binary, so a bare
# `repro build` builds what its graph declares outside the `test` collection:
# every test binary, in each of the three `test-orc` modes (release, debug,
# danger). The graph is `repro.nim`.
build:
    repro build

# Test: the repro graph's `test` collection, which compiles and runs every
# test file in the three modes `test-orc` covers (orc + threads:on with
# -d:release, -d:debug and -d:danger), under the same style gate (config.nims).
# `test-orc` and the other matrix recipes below still call `nim` directly.
test:
    repro test

# Lint: nim check + nixfmt --check.
lint: lint-nim lint-nix

lint-nim:
    @mkdir -p test-logs
    nim check {{nim-flags}} {{src-paths}} --mm:orc --nimcache:{{nimcache}}/src/nim_libvterm_check src/nim_libvterm.nim 2>&1 | tee test-logs/lint-nim.log
    @for t in {{tests}}; do \
      echo "Checking $t"; \
      nim check {{nim-flags}} {{src-paths}} --mm:orc --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_check $t 2>&1 | tee -a test-logs/lint-nim.log; \
    done

lint-nix:
    nixfmt --check flake.nix

format: format-nim format-nix

format-nim:
    @if command -v nimpretty >/dev/null 2>&1; then \
      nimpretty src/nim_libvterm.nim src/nim_libvterm/*.nim tests/*.nim; \
    else \
      echo "nimpretty not available; skipping Nim formatting"; \
    fi

format-nix:
    nixfmt flake.nix

# Single-source-of-truth version bump.
bump-version version:
    sed -i 's/^version[[:space:]]*=.*/version       = "{{version}}"/' nim_libvterm.nimble

# --- Charter matrix (memory managers x compile modes x threading) ---
#
# Each `test-<axis>` recipe runs the full test list under one
# configuration. CI runs them in parallel via the matrix in
# .github/workflows/ci.yml.

# Memory-manager axes.
test-arc:
    just _matrix arc release on
    just _matrix arc debug on
    just _matrix arc danger on

test-orc:
    just _matrix orc release on
    just _matrix orc debug on
    just _matrix orc danger on

test-refc:
    just _matrix refc release on
    just _matrix refc debug on
    just _matrix refc danger on

# Threading off -- only meaningful on a couple of points; expensive to
# do combinatorially.
test-threads-off:
    just _matrix orc release off
    just _matrix arc release off

# Sanitizers (Linux/amd64 only). Each recipe builds with -d:useMalloc and
# clang+sanitizer flags. We intentionally use `-d:release` AND `-d:danger`
# so we cover both the optimisation level Nim runs benchmarks at AND the
# "live release" build users will see -- sanitizers catch different bugs
# in each.
test-asan:
    @mkdir -p test-logs
    @for mode in release danger; do \
      for t in {{tests}}; do \
        echo "[asan/$mode] $t"; \
        CC=clang CXX=clang++ \
        nim c {{nim-flags}} {{src-paths}} \
          --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_r \
          --mm:orc -d:$mode -d:useMalloc \
          --cc:clang \
          --passC:-fsanitize=address --passL:-fsanitize=address \
          --debugger:native \
          -r $t 2>&1 | tee -a test-logs/asan-$mode.log; \
      done; \
    done

test-ubsan:
    @mkdir -p test-logs
    @for t in {{tests}}; do \
      echo "[ubsan] $t"; \
      CC=clang CXX=clang++ \
      nim c {{nim-flags}} {{src-paths}} \
        --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_r \
        --mm:orc -d:release -d:useMalloc \
        --cc:clang \
        --passC:-fsanitize=undefined --passL:-fsanitize=undefined \
        -r $t 2>&1 | tee -a test-logs/ubsan.log; \
    done

test-tsan:
    @mkdir -p test-logs
    @for t in {{tests}}; do \
      echo "[tsan] $t"; \
      CC=clang CXX=clang++ \
      nim c {{nim-flags}} {{src-paths}} \
        --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_r \
        --mm:orc -d:release -d:useMalloc --threads:on \
        --cc:clang \
        --passC:-fsanitize=thread --passL:-fsanitize=thread \
        -r $t 2>&1 | tee -a test-logs/tsan.log; \
    done

test-lsan:
    @mkdir -p test-logs
    @for t in {{tests}}; do \
      echo "[lsan] $t"; \
      CC=clang CXX=clang++ \
      nim c {{nim-flags}} {{src-paths}} \
        --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_r \
        --mm:orc -d:release -d:useMalloc \
        --cc:clang \
        --passC:-fsanitize=leak --passL:-fsanitize=leak \
        -r $t 2>&1 | tee -a test-logs/lsan.log; \
    done

# Valgrind memcheck -- the secondary leak verification beyond LSan.
test-valgrind:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    for t in {{tests}}; do
      out=test-logs/valgrind-$(basename $t .nim)
      echo "[valgrind] $t"
      nim c {{nim-flags}} {{src-paths}} \
        --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)_r \
        --mm:orc -d:release -d:useMalloc \
        --debugger:native \
        -o:$out $t 2>&1 | tee -a test-logs/valgrind.log
      valgrind --leak-check=full --show-leak-kinds=all --error-exitcode=1 \
        $out 2>&1 | tee -a test-logs/valgrind.log
    done

# Heavy-weight (100k cycle) leak tests -- opt-in.
test-leaks-heavy:
    @mkdir -p test-logs
    nim c {{nim-flags}} {{src-paths}} \
      --nimcache:{{nimcache}}/tests/test_no_leaks_r \
      --mm:orc -d:release -d:nimLibvtermHeavy \
      -r tests/test_no_leaks.nim 2>&1 | tee test-logs/leaks-heavy.log

# Convenience aggregate: everything CI runs on a Linux runner.
test-all: test-arc test-orc test-refc test-threads-off
    @echo "Charter primary matrix complete."

# Internal: one matrix cell.  $1=mm, $2=mode, $3=threads
_matrix mm mode threads:
    @mkdir -p test-logs
    @case "{{mode}}" in debug) sfx=_d;; *) sfx=_r;; esac; \
    for t in {{tests}}; do \
      echo "[{{mm}}/{{mode}}/threads:{{threads}}] $t"; \
      nim c {{nim-flags}} {{src-paths}} \
        --nimcache:{{nimcache}}/$(dirname $t)/$(basename $t .nim)$sfx \
        --mm:{{mm}} -d:{{mode}} --threads:{{threads}} \
        -r $t 2>&1 | tee -a test-logs/{{mm}}-{{mode}}-threads-{{threads}}.log; \
    done

# Clean test-logs and nim caches -- useful before a fresh CI-style run.
clean:
    rm -rf test-logs nim-cache .nimcache
    find tests -maxdepth 1 -type f -executable -name "test_*" -not -name "*.nim" -delete

# Benchmarks -- placeholder. Real benchmarks (Sixel decode, Kitty
# graphics decode) land alongside the deferred image decoders.
bench:
    @echo "nim-libvterm has no benchmarks yet -- pending image-decoder follow-up."

bench-quick:
    @echo "nim-libvterm has no benchmarks yet -- pending image-decoder follow-up."

# Entering the dev shell from another git repository must write nothing there.
# Runs `nix develop`, so it is not part of the in-shell test recipes.
test-dev-shell:
    bash tests/test_dev_shell_writes_nothing_elsewhere.sh

# Compile the CI engine's real reader (the fleet Reprobuild pin) against the
# shipping lock. Needs adjacent metacraft-github-actions (pins/reprobuild.json)
# and Reprobuild Git checkouts, the latter containing the pinned revision
# (or --reprobuild <dir>), and python3.
test-ci-engine-lock:
    python3 tests/test_ci_engine_reads_committed_lock.py

# Check that the native Windows ARM64 runquota policy names no pinned values and
# that its PowerShell derivation resolves the fleet Reprobuild pin. Needs pwsh,
# adjacent metacraft-github-actions (pins/reprobuild.json), reprobuild and
# runquota Git checkouts (or --pin/--revision, --reprobuild/--runquota) and
# network access for the nim-shm-lease fetch.
test-native-arm-runquota-policy:
    python3 tests/test_native_arm_runquota_policy.py

# Check that the Windows ARM64 leg asks setup-dev-env for no job-scoped Git
# credential and no exported build environment, and that the pinned
# setup-dev-env revision has both inputs. Needs an adjacent
# metacraft-github-actions Git checkout.
test-native-arm-job-env:
    python3 tests/test_native_arm_job_env.py --actions ../metacraft-github-actions

# Check that every `steps.<id>` reference in the workflows names the id of an
# earlier step of the same job: GitHub reads an unknown id as ''. The two
# workflows name their setup-dev-env step differently (dev-env, source_setup),
# so a step copied between them must change its references. Needs python3 only.
test-workflow-step-refs:
    python3 tests/test_workflow_step_refs.py

# Check that the Windows ARM64 corpus census (ci/windows-native-arm-sdk.ps1)
# expects every module repro.nim declares in every mode, and still requires the
# original thirty-nine. Needs python3 only.
test-native-arm-corpus-census:
    python3 tests/test_native_arm_corpus_census.py

# Check that Windows x64 takes Nim from the reprobuild `nim` package: the
# Windows import in repro.nim, the x86_64-windows `nim = "tarball"` override in
# repro-tool-provisioning.toml, the ARM64 leg's `nim=path` flag and the bind
# script's tarball pin, and runs the bind script's profile check under pwsh
# (the pinned URL, `cache` and `existing` are accepted as tarballSelectedUrl).
# Needs python3 (3.11+, for tomllib) and pwsh; run in the dev shell.
test-windows-nim-from-package:
    python3 tests/test_windows_nim_from_package.py
