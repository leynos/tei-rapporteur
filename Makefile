.PHONY: help all clean fetch test prepare-nested-builds prepare-ui test-doc build release lint fmt check-fmt typecheck \
	markdownlint nixie validate-xml json-schema test-workflow-contracts \
	spelling interrogate

APP ?= tei-rapporteur
CARGO ?= cargo
BUILD_JOBS ?=
# The build standard: every `rustflags` source in `.cargo/config.toml` carries
# the parallel frontend, and the Linux source adds `mold`. Assigning `RUSTFLAGS`
# replaces those sources outright, so the targets that assign it restate the
# flags here. The recipes add them to any inherited `RUSTFLAGS` (setup-rust
# exports one in CI) instead of replacing it. `make release` adds neither
# standard flag; coverage takes neither only when its caller exports
# `RUSTFLAGS`, as setup-rust does in CI.
STANDARD_THREADS_FLAG ?= -Zthreads=8
STANDARD_MOLD_FLAG ?= -Clink-arg=-fuse-ld=mold
BUILD_HOST_OS ?= $(shell uname -s)
# `mold` is added only when the machine doing the build is Linux (only Make can
# tell whether it has `mold`) and the compilation target is Linux too, which is
# the host unless `CARGO_BUILD_TARGET` names another triple. Android triples
# contain `-linux-` but report `target_os = "android"`, so they are not Linux.
STANDARD_TARGET_IS_LINUX = $(if $(CARGO_BUILD_TARGET),$(or $(filter host-tuple,$(CARGO_BUILD_TARGET)),$(and $(findstring -linux-,$(CARGO_BUILD_TARGET)),$(if $(findstring -android,$(CARGO_BUILD_TARGET)),,yes))),yes)
STANDARD_RUSTFLAGS = $(STANDARD_THREADS_FLAG)$(if $(filter Linux,$(BUILD_HOST_OS)),$(if $(STANDARD_TARGET_IS_LINUX), $(STANDARD_MOLD_FLAG)))
# Release builds add neither standard flag: assigning `RUSTFLAGS`, even to an
# empty inherited value, displaces every `rustflags` source in the
# configuration, and a caller's own value passes through untouched.
RELEASE_RUSTFLAGS = RUSTFLAGS="$${RUSTFLAGS-}"
# Debug builds keep a caller's exported flags and add the standard ones,
# since an inherited `RUSTFLAGS` would otherwise displace the configuration.
DEBUG_RUSTFLAGS = RUSTFLAGS="$${RUSTFLAGS:+$$RUSTFLAGS }$(STANDARD_RUSTFLAGS)"
# Gate targets also deny warnings.
GATE_RUSTFLAGS = RUSTFLAGS="$${RUSTFLAGS:+$$RUSTFLAGS }-D warnings $(STANDARD_RUSTFLAGS)"
CLIPPY_FLAGS ?= --all-targets --all-features -- -D warnings
RUSTDOC_FLAGS ?= --cfg docsrs -D warnings
MDLINT ?= markdownlint-cli2
# `make fmt` and `make check-fmt` call mdtablefix directly. `--git` selects the
# Markdown files Git tracks and `--include-untracked` adds the untracked files
# Git does not ignore, so a new document is formatted before it is staged.
# Both modes need mdtablefix 0.6.0 or later; CI pins the version at the
# install-mdtablefix step.
MDTABLEFIX ?= mdtablefix
MDTABLEFIX_SELECT = --git --include-untracked
MDTABLEFIX_RULES = --wrap --renumber --breaks --ellipsis --fences
NIXIE ?= nixie
USER_BIN_PATH := $(HOME)/.cargo/bin:$(HOME)/.local/bin
FIXTURES_DIR ?= target/fixtures
TIME_BIN ?= /usr/bin/time
TIME_ARGS ?= -v
# Every uv call but the spelling builder's goes through the vendored helper,
# which cleans the environment, uses the global uv cache, runs offline first and
# goes online at most once. See
# https://github.com/leynos/shared-actions/tree/main/uv_gate for the contract.
# `scripts/uv_gate.py` is the shared-actions helper, vendored byte for byte, so
# update it by copying the canonical file, never by editing it here.
UV_GATE ?= python3 scripts/uv_gate.py
UV ?= uv
PYTEST_VERSION ?= 9.2.0
PYYAML_VERSION ?= 6.0.3
# The CV-005 CodeScene contracts live in shared-actions and run from a full
# commit, so a fix is a pin bump. `.github/cv005.toml` holds this repository's
# only parameters.
CV005_CONTRACTS_REF ?= a38feb9be25755c30eca5bda96bd3786a5b89c6b
CV005_CONTRACTS = $(UV_GATE) tool --python 3.13 --from 'git+https://github.com/leynos/shared-actions@$(CV005_CONTRACTS_REF)\#subdirectory=packages/cv005-contracts' -- cv005-contracts
TYPOS_CONFIG_BUILDER_VERSION ?= v0.1.3
# The spelling builder runs directly, at a release tag, because
# `spelling-config-baseline` requires exactly that shape and the helper refuses
# a Git spec that is not a full commit.
TYPOS_CONFIG_BUILDER = $(UV) tool run --python 3.14 --from \
	"git+https://github.com/leynos/typos-config-builder.git@$(TYPOS_CONFIG_BUILDER_VERSION)" \
	typos-config-builder
# Interrogate measures docstring presence over every Python file the repository
# owns: the Python package, the type-stub sources and the workflow-contract
# tests. Ruff owns docstring style, but this repository does not run it.
INTERROGATE_VERSION ?= 1.7.0
INTERROGATE_TARGETS ?= python scripts tei-py/python tests
# Level 2 prints a MISSED row per undocumented definition, which the
# `interrogate` target fails on: the rounded percentage alone passes a lone gap.
INTERROGATE_FLAGS ?= -vv --ext pyi --fail-under 100
# No `--python` pin: asking uv for a managed interpreter downloads one, and
# the PyO3 crates then link against it instead of the runner's Python.
INTERROGATE = $(UV_GATE) tool \
	--from 'interrogate==$(INTERROGATE_VERSION)' -- interrogate

MDLINT_BIN := $(shell command -v $(MDLINT) 2>/dev/null || true)

build: ## Build all workspace crates in debug mode
	$(DEBUG_RUSTFLAGS) $(CARGO) build --workspace $(BUILD_JOBS)

release: ## Build all workspace crates in release mode
	$(RELEASE_RUSTFLAGS) $(CARGO) build --workspace --release $(BUILD_JOBS)

all: build spelling ## Build the workspace and enforce spelling

clean: ## Remove build artefacts
	$(CARGO) clean
	rm -rf .uv-cache .uv-tools

fetch: ## Download the locked dependencies once, so nested cargo runs offline
	$(CARGO) fetch --locked

# Pay for the nested build the `ui` trybuild test starts inside its own timed
# body, with no wall-clock cap: on a saturated host the wait for a compile slot
# can outlast any fixed allowance, and the CI job ceiling bounds the run
# instead. `make test` adds the gate's flags to any inherited `RUSTFLAGS`; the
# nextest setup script that delegates here for a direct or coverage run passes
# `NESTED_WARMUP_INHERIT=1` on the command line, so the warm-up builds under
# exactly the caller's environment (an unset `RUSTFLAGS` stays unset and
# `.cargo/config.toml` applies). Only a command-line setting counts, and only
# when every goal is a `prepare-*` target, so neither an exported variable nor
# `make test NESTED_WARMUP_INHERIT=1` can switch `make test` off the gate's
# flags. A failing warm-up fails with its own error.
WARMUP_ENV = $(if $(and $(filter command line,$(origin NESTED_WARMUP_INHERIT)),$(NESTED_WARMUP_INHERIT),$(if $(filter-out prepare-%,$(MAKECMDGOALS)),,1)),,$(GATE_RUSTFLAGS))

prepare-ui: fetch ## Warm the trybuild fixtures the tei-py ui test compiles
	$(WARMUP_ENV) $(CARGO) test --offline --locked -p tei-py --all-features --test ui $(BUILD_JOBS) -- --test-threads=1

prepare-nested-builds: prepare-ui ## Warm every nested build the tests start

test: fetch prepare-nested-builds test-doc ## Run tests with warnings treated as errors
	NESTED_BUILDS_PREPARED=1 $(GATE_RUSTFLAGS) $(CARGO) nextest run --workspace --all-targets --all-features $(BUILD_JOBS)

test-doc: ## Run documentation tests (nextest does not execute them)
	# --all-features: `tei_py::test_support` compiles only under `cfg(test)`
	# or `feature = "test-support"`, and rustdoc sets neither for doctests.
	$(GATE_RUSTFLAGS) $(CARGO) test --doc --workspace --all-features $(BUILD_JOBS)

lint: interrogate yamllint actionlint ## Build documentation, run Clippy and the Whitaker Dylint suite with warnings denied, and enforce Python docstring coverage
	$(GATE_RUSTFLAGS) RUSTDOCFLAGS="$(RUSTDOC_FLAGS)" $(CARGO) doc --workspace --no-deps
	$(GATE_RUSTFLAGS) $(CARGO) clippy $(CLIPPY_FLAGS)
	PATH="$${XDG_BIN_HOME:-$(HOME)/.local/bin}:$(USER_BIN_PATH):$(PATH)" CARGO_UNSTABLE_CODEGEN_BACKEND=true CARGO_PROFILE_DEV_CODEGEN_BACKEND=llvm RUSTFLAGS="-D warnings" whitaker --all -- --all-targets --all-features

# Interrogate rounds its percentage to one decimal, so `--fail-under 100` alone
# passes a lone gap in a large repository; fail on any MISSED row as well.
interrogate: ## Enforce complete Python docstring coverage
	@report="$$($(INTERROGATE) $(INTERROGATE_FLAGS) $(INTERROGATE_TARGETS))"; \
	  status=$$?; \
	  printf '%s\n' "$$report"; \
	  test "$$status" -eq 0 || exit "$$status"; \
	  if printf '%s\n' "$$report" | grep -q '| *MISSED |'; then \
	    printf '%s\n' 'interrogate: undocumented definitions remain; see the MISSED rows above' >&2; \
	    exit 1; \
	  fi

fmt: ## Format Rust and Markdown sources
	$(CARGO) fmt --all
	$(MDTABLEFIX) --in-place $(MDTABLEFIX_SELECT) $(MDTABLEFIX_RULES)
	$(MDLINT) --fix "**/*.md"

check-fmt: ## Verify formatting
	$(CARGO) fmt --all -- --check
	$(MDTABLEFIX) --check $(MDTABLEFIX_SELECT) $(MDTABLEFIX_RULES)

test-workflow-contracts: ## Validate the workflow contracts, including the CV-005 CodeScene shape
	$(CV005_CONTRACTS) check --repository .
	$(UV_GATE) tool --python 3.13 --from 'pytest==$(PYTEST_VERSION)' --with 'pyyaml==$(PYYAML_VERSION)' \
		-- pytest tests/workflow_contracts -q

typecheck: ## Typecheck all workspace crates
	$(GATE_RUSTFLAGS) $(CARGO) check --workspace --all-targets --all-features $(BUILD_JOBS)

markdownlint: spelling ## Lint Markdown files
	@if [ -n "$(MDLINT_BIN)" ]; then \
		"$(MDLINT_BIN)" "**/*.md" "#.uv-cache" "#.uv-tools"; \
	elif [ -x "$(HOME)/.bun/bin/markdownlint-cli2" ]; then \
		"$(HOME)/.bun/bin/markdownlint-cli2" "**/*.md" "#.uv-cache" "#.uv-tools"; \
	else \
		echo "error: markdownlint-cli2 not found; install it or set MDLINT=/path/to/markdownlint-cli2"; \
		exit 1; \
	fi

spelling: ## Enforce en-GB-oxendict in tracked text
	$(TYPOS_CONFIG_BUILDER) gate --repository . --scope all

nixie: ## Validate Mermaid diagrams
	$(NIXIE) --no-sandbox --max-concurrency 1

validate-xml: ## Validate XML fixtures against the Relax NG schema using jing
	@command -v jing >/dev/null 2>&1 || { echo "error: jing not found; install with 'apt-get install jing-trang' or 'brew install jing'"; exit 1; }
	$(CARGO) run --package tei-xml --bin generate-fixtures $(BUILD_JOBS) -- $(FIXTURES_DIR)
	@xml_files="$$(find $(FIXTURES_DIR) -maxdepth 1 -name '*.xml' 2>/dev/null)"; \
	if [ -z "$$xml_files" ]; then \
		echo "error: no XML fixtures found in $(FIXTURES_DIR)"; exit 1; \
	fi; \
	for xml in $$xml_files; do \
		echo "Validating $$xml…"; \
		jing $(FIXTURES_DIR)/tei-episodic-profile.rng "$$xml" || exit 1; \
	done
	@echo "All fixtures validated successfully"

json-schema: ## Generate JSON Schema snapshots for TeiDocument
	$(CARGO) run --package tei-serde --bin generate-json-schema $(BUILD_JOBS)

bench: ## Run performance benchmarks
	$(CARGO) bench --package tei-xml --features streaming $(BUILD_JOBS)

bench-memory: ## Measure peak memory usage during parsing (GNU time required; see TIME_BIN)
	$(CARGO) build --release --package tei-xml --features streaming --example bench_memory $(BUILD_JOBS)
	@echo "=== Streaming parser memory usage ==="
	@$(TIME_BIN) $(TIME_ARGS) ./target/release/examples/bench_memory streaming 2>&1 | grep -E "(Maximum resident|Command)" || true
	@echo "=== Full document parser memory usage ==="
	@$(TIME_BIN) $(TIME_ARGS) ./target/release/examples/bench_memory full 2>&1 | grep -E "(Maximum resident|Command)" || true
	@echo "Note: Requires GNU time for -v flag (Linux default). On macOS: brew install gnu-time && TIME_BIN=gtime make bench-memory"

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?##' $(MAKEFILE_LIST) | \
	awk 'BEGIN {FS=":"; printf "Available targets:\n"} {printf "  %-20s %s\n", $$1, $$2}'

YAMLLINT ?= yamllint
ACTIONLINT ?= actionlint

.PHONY: yamllint actionlint

# yamllint reads `.yamllint.yml`, which extends `.yamllint-estate.yml`, and
# resolves that path against the current directory, so run it from the root.
yamllint: SHELL := bash
yamllint: .SHELLFLAGS := -eo pipefail -c
yamllint: ## Lint every tracked YAML file strictly
	git ls-files -z '*.yml' '*.yaml' | xargs -0 -r $(YAMLLINT) --strict --

actionlint: ## Lint the GitHub Actions workflows, including their shell scripts
	$(ACTIONLINT)
