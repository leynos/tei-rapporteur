# Developers guide

This guide records internally facing conventions that are not part of the
public user API.

## Spoken text extraction

Spoken-runtime extraction follows Architectural Decision Record (ADR) 006 and
is owned by Rust. Keep the public segment value types and normalization helpers
in `tei-core`, keep XML traversal and profile checks in `tei-xml`, and keep
Python as a thin PyO3 adapter. Python code must not reimplement TEI spoken-text
semantics or parse XML locally.

The current `tei_xml::spoken_text_segments` implementation is a streaming
adapter over `quick-xml`. It returns shared `tei_core::SpokenTextSegment`
values and enforces a narrow spoken-runtime body profile while the broader
canonical `TeiDocument` model is extended in a later milestone. When adding or
changing included, excluded, or silent-boundary elements, update the predicate
helpers in `tei-xml/src/spoken/predicates.rs`, the XML behaviour tests in
`tei-xml/tests/spoken_text.rs`, the Python binding tests, and the user guide in
the same change.

Excluded inline elements and silent markers must be represented as boundaries
that contribute no words. Do not count a nested `<seg>` twice: inline
segmentation contributes to its enclosing spoken block unless it is standalone
in a spoken context.

## Fetching dependencies before tests

Tests and the coverage run can start their own `cargo`. Cargo resolves
dependencies while it holds the package-cache lock in `$CARGO_HOME`, so a nested
`cargo` that resolves cold can wait on another repository's build for many
minutes. The fix is to fetch once, before any test starts:

- `make test` depends on the `fetch` target, which runs
  `cargo fetch --locked`. A failed fetch stops the run.
- `ci.yml` and `coverage-main.yml` run `cargo fetch --locked` as an
  unconditional step before the doc-test and coverage steps, with no `|| true`.

Prepare a direct or offline run with `cargo fetch --locked` first. The estate
lint rule `nested-cargo-offline-tests` checks both.

## XML attribute extraction

`tei-xml/src/attributes.rs` owns shared `quick-xml` attribute extraction for
the spoken-text extractor and the streaming parser. Use
`extract_normalized_attribute` for isolated lookups and
`NormalizedAttributes::from_element` when a handler needs several attributes
from the same `BytesStart`. The latter collects attributes once and serves
repeated lookups from an element-local cache, which keeps hot parser paths from
re-scanning the same start tag for each field.

The helper normalizes attributes with `XmlVersion::Implicit1_0`. The parser
states currently do not retain the XML declaration beside start-element events,
and XML 1.0 is the specification default when a declaration is absent. If the
parsers later preserve XML version state, thread that version into this module
first so spoken-text and streaming behaviour remain aligned.

## Behaviour scenario binding

Prefer `rstest-bdd` name-based scenario binding for behaviour tests. Use the
exact Gherkin `Scenario:` title in each `#[scenario(..., name = "...")]`
attribute so Rust test functions are independent of feature-file ordering. Do
not add new index-based bindings unless an upstream limitation makes them
unavoidable and the same change documents the limitation.

When splitting one feature across several Rust modules, make the module
relationship explicit in module documentation. The parent module should state
which child modules extend its fixtures or shared state, and child modules
should state which parent module they serve.

Binding guard tests that assert parity between feature-file scenarios and Rust
test bindings must call `insta::assert_debug_snapshot!` to record the expected
set of bound scenario names explicitly before the parity assertion. The
snapshot makes the binding set visible in code review, and `insta`'s diff
output surfaces regressions more clearly than a bare `assert_eq!` failure.
Commit snapshot files under the matching `tei-core/tests/**/snapshots/`
directory, such as `tei-core/tests/validation_behaviour/snapshots/` for the
validation guards, and update them with `cargo insta review` or
`INSTA_UPDATE=always cargo test` whenever binding changes are intentional.

## Spoken text observability

`tei_xml::spoken_text_segments` emits `tracing` debug events only. Library
callers own subscriber installation and export. The event schema is stable
enough for benchmark and diagnostic consumers:

- `spoken_text_parse_started`: includes `input_bytes`.
- `spoken_text_element_enter`: includes `element`, `is_empty`, `phase`, and
  `stack_depth`.
- `spoken_text_phase_transition`: includes `from` and `to`.
- `spoken_text_phase_rejected`: includes `phase`, `next`, and `error`.
- `spoken_text_unsupported_body_element`: includes `element`, `phase`, and
  `stack_depth`.
- `spoken_text_segment_started`: includes `element`, `kind`, `locator`, and
  `has_xml_id`.
- `spoken_text_segment_suppressed`: includes `element` and `locator`.
- `spoken_text_segment_emitted`: includes `element`, `locator`, and
  `text_bytes`.
- `spoken_text_parse_finished`: includes `input_bytes`, `segment_count`, and
  `elapsed_microseconds`.
- `spoken_text_parse_error`: includes `error`; parser-state failures also
  include `phase` and `stack_depth`.

Treat `input_bytes`, `segment_count`, `text_bytes`, and `elapsed_microseconds`
as the metrics surface for spoken extraction. Throughput dashboards should
derive rates from those fields rather than adding counters in the library.

## tei-py build requirements

`tei-py` uses PyO3 for the Python binding layer. The current supported PyO3
minor series is `0.28.x`, with `pyo3` pinned to `0.28.3` and the direct
`pyo3-build-config` build dependency pinned to `0.28.3`.

Keep `pyo3` and `pyo3-build-config` on the same minor series. PyO3 uses the
build configuration crate to resolve interpreter configuration and emit cfg
flags consumed by the runtime crate. Mixing minor series risks subtle build
configuration mismatches, including cfg flags or generated binding assumptions
that no longer match the runtime dependency.

The `tei-py` crate enables `auto-initialize` by default so tests and Rust-side
helpers can attach to an embedded Python interpreter without requiring every
caller to perform explicit interpreter initialization first. Wheel builds
disable default features and use only `extension-module` so PyO3 emits
extension-safe linker flags without linking `libpython`. The
`pyo3-build-config` dependency enables `resolve-config` so `tei-py/build.rs`
can resolve the active Python configuration and apply the PyO3 cfg values
needed by the crate.

The `test-support` feature enables the `test_support` module, which provides
`msgspec` bootstrapping, the process-wide Python import-state lock, and the
`with_python` synchronization helper used by unit and BDD integration tests.
The feature is opt-in: integration test targets that import
`tei_py::test_support` must run with `--features test-support` or declare
`required-features = ["test-support"]`. Wheel builds pass
`--no-default-features` and must not activate `test-support`; doing so would
link test infrastructure into the production extension module.

## Tei-py UI compile tests

`tei-py` uses `trybuild` as a dev-dependency for UI tests that assert
compile-time API behaviour. The harness lives in `tei-py/tests/ui.rs` and calls
`trybuild::TestCases::new().compile_fail("tests/ui/*.rs")`, so each Rust file
under `tei-py/tests/ui/` must fail to compile and must have a committed matching
`.stderr` snapshot.

Use UI tests when a runtime test cannot prove a public or hidden-public Rust
API rejects an invalid type. Name fixtures after the behaviour being guarded,
for example `non_pycallargs_rejected.rs`, and commit the generated
`non_pycallargs_rejected.stderr` beside it. To add a fixture, create the
compile-fail `.rs` file, run `cargo test -p tei-py --test ui`, inspect the
generated snapshot under `tei-py/wip/`, then move the `.stderr` file into
`tei-py/tests/ui/` only when the compiler error demonstrates the intended
contract.

The default nextest profile gives `tei-py::ui` a longer timeout than ordinary
tests because `trybuild` starts a nested Cargo build. In the
`cargo llvm-cov --target-dir ...` CI path, `cargo-llvm-cov` redirects compiled
artefacts without exporting that directory as `CARGO_TARGET_DIR` for child
Cargo processes. The nested `trybuild` invocation therefore cannot see the
coverage wrapper's target directory, starts cold, and can overrun the ordinary
nextest timeout. Export `CARGO_TARGET_DIR` before launching `cargo test` in CI
when the `cargo-llvm-cov` wrapper is in use; that gives the nested build the
same target directory as the outer build. `.config/nextest.toml` allows the UI
harness five minutes so this wrapper-specific cold-build path does not fail
before the shared target directory workaround is applied.

The trybuild fixture tree is not paid for inside the timed test or any kill
timer. `make prepare-nested-builds` (target `prepare-ui`) runs the `ui` test
once, serially, with no wall-clock cap: on a saturated host the wait for a
compile slot can outlast any fixed allowance, which cancels a whole run with no
test executed when the build runs as a nextest setup script with
`terminate-after`. `make test` depends on the target and sets
`NESTED_BUILDS_PREPARED`. A direct or coverage `cargo nextest run` that selects
the `ui` binary runs the `warm-ui` setup script, which delegates to the same
target with `NESTED_WARMUP_INHERIT=1` (so the warm-up builds under exactly the
caller's `RUSTFLAGS`) and carries no `terminate-after`. Such a run still pays
for the delegated warm-up inside the run-wide `global-timeout`; that is the
remaining limit, and `make test` is not exposed to it.

The first fixture, `tei-py/tests/ui/non_pycallargs_rejected.rs`, verifies that
`run_with_kwargs` rejects a plain `String` because `String` does not implement
`RunWithKwargsArgs<'py>`.

## tei-py test-support API

`tei-py/src/test_support/bootstrap.rs` contains the hidden-public
`run_with_kwargs` helper used by the `msgspec` bootstrap path and UI compile
tests:

```rust
#[doc(hidden)]
pub fn run_with_kwargs<'py, A>(
    run: &Bound<'py, PyAny>,
    args: A,
    kwargs: &Bound<'py, PyDict>,
)
where
    A: RunWithKwargsArgs<'py>,
```

`run_with_kwargs` is `#[doc(hidden)] pub` rather than `pub(crate)` because
trybuild compiles each `tests/ui/*.rs` fixture as an **independent external
crate**; `pub(crate)` items are invisible to external crates, so the fixture's
`use tei_py::test_support::run_with_kwargs` would fail to resolve without full
`pub` visibility. `#[doc(hidden)]` suppresses the item from rustdoc so it does
not appear as a documented stable API.

Any future caller must pass an argument value that implements
`RunWithKwargsArgs<'py>`. That wrapper delegates to PyO3's `PyCallArgs` bound
used by `PyAnyMethods::call`, so the helper stays hidden-public while the docs
keep the crate-owned trait name. When the intended Python call receives one
positional argument, wrap that argument in a Rust one-tuple, such as
`(args_tuple,)`.

`RunWithKwargsArgs<'py>` is deliberately single-use. It exists so this crate,
not PyO3, owns the `#[diagnostic::on_unimplemented]` message that drives the
compile-fail snapshot. Binding `run_with_kwargs` directly to
`pyo3::call::PyCallArgs<'py>` would make the expected stderr depend on PyO3's
diagnostic wording, so a PyO3 minor release could silently break the committed
snapshot without any `tei-py` API change. The diagnostic notes on
`RunWithKwargsArgs<'py>` are therefore the source of
`non_pycallargs_rejected.stderr`, not a copy of upstream output. Do not remove
the wrapper unless the UI test is intentionally moved to a different
crate-owned compile-fail boundary.

Only `bootstrap_msgspec` and `with_python` are documented public exports from
this module. They are thread-safe: `bootstrap_msgspec` delegates to the
`Once`-guarded bootstrap while attached to the Python interpreter through the
shared import-state lock. It may run subprocess installers and mutate Python
import state, so treat it as a bootstrap command rather than a pure
availability query. `with_python` acquires the same lock before calling
`Python::attach`. `run_with_kwargs` and `RunWithKwargsArgs` are hidden-public
bootstrap helpers: the `msgspec` installer path uses them to call
`subprocess.run`, and UI compile tests use them to lock down the crate-owned
argument diagnostic.

The test-only coverage for this surface lives in
`tei-py/src/test_support/tests.rs` and the colocated
`tei-py/src/test_support/tests/` submodules. The parent test module owns the
deterministic checks for subprocess invocation shapes, `uv`/`pip` fallback
behaviour, availability reporting, and the import-state locking contract.
`subprocess_mocks.rs` owns the `subprocess.run` monkeypatch and restoration
guards, while `shutil_mocks.rs` owns the `shutil.which` restore guard used by
`has_uv` tests.

Tests that monkeypatch Python process-global state must hold the relevant RAII
guard for the full patch lifecycle. Lock acquisition must tolerate poisoning
with `unwrap_or_else(std::sync::PoisonError::into_inner)` or equivalent so one
failed test does not cascade into unrelated failures. Restoration guards should
surface cleanup failures when a test is otherwise succeeding, but must check
`std::thread::panicking()` and log to stderr instead of panicking again during
unwind.

### Thread safety for tests that mutate Python import state

Any test that modifies `sys.modules`, installs or removes entries from
`sys.meta_path`, or otherwise mutates the shared Python interpreter's import
state must acquire the process-wide `python_import_state_lock()` guard before
entering the `Python::attach` block:

```rust
let _import_state_lock = python_import_state_lock();
Python::attach(|py| {
    // mutate sys.modules here
});
```

The guard is an RAII `MutexGuard<'static, ()>` backed by a process-wide
`static Mutex`. Holding it prevents a concurrent test thread from observing a
partially-modified module registry. Release happens automatically when the
guard drops at the end of the enclosing scope.

`python_import_state_lock()` is intentionally `pub(super)` inside
`test_support`: it is visible to sibling modules such as `test_support::tests`,
but it is not part of the public `test_support` API and is not re-exported for
BDD integration tests. BDD tests should use `with_python`, which is the public
wrapper that acquires the same lock.

Prefer `with_python(|py| { ... })` over the raw `python_import_state_lock()` +
`Python::attach(...)` pair. `with_python` acquires the lock and attaches in one
call, making it impossible to forget the guard. Only reach for
`python_import_state_lock()` directly when the guard must outlive a single
`Python::attach` block.

If a test panics while holding the lock, the `Mutex` is poisoned. The
implementation recovers from a poisoned state by calling
`unwrap_or_else(|e| e.into_inner())` so subsequent tests are not blocked.

### Restoring `sys.modules` entries with RAII guards

Any test that inserts, replaces, or removes a `sys.modules` entry must restore
the registry to its exact pre-test state on scope exit, including panic unwind
on LLVM, the default backend (Cranelift does not run destructors while
unwinding; see "Cranelift backend support"). Manual `del_item` or `set_item`
calls in test teardown are forbidden; they are silently skipped when the test
panics and leak state into every subsequent in-process test.

Use an RAII guard that snapshots the entry in its constructor and restores it in
`Drop`. The canonical pattern in `tei-py` is `RestoreStructs` in
`tei-py/src/tests/bindings_tests.rs`:

```rust
struct RestoreStructs<'py> {
    sys_modules: Bound<'py, pyo3::types::PyAny>,
    previous: Option<Bound<'py, pyo3::types::PyAny>>,
}

impl<'py> RestoreStructs<'py> {
    /// Snapshots `sys.modules["tei_rapporteur.structs"]` and removes the
    /// entry so the test starts from a clean state.  `Drop` restores the saved
    /// entry when one existed, or deletes the key when it was absent.
    fn new(sys_modules: &Bound<'py, pyo3::types::PyAny>) -> Self {
        let previous = sys_modules.get_item("tei_rapporteur.structs").ok();
        sys_modules.del_item("tei_rapporteur.structs").ok();
        Self {
            sys_modules: sys_modules.clone(),
            previous,
        }
    }
}

impl Drop for RestoreStructs<'_> {
    fn drop(&mut self) {
        if let Some(previous) = self.previous.take() {
            self.sys_modules
                .set_item("tei_rapporteur.structs", previous)
                .ok();
        } else {
            self.sys_modules.del_item("tei_rapporteur.structs").ok();
        }
    }
}
```

The `Drop` implementation has two branches:

- **`Some(previous)`** — the entry existed before the test; restore it.
- **`None`** — the entry was absent before the test; delete any entry the test
  body may have inserted, returning the registry to its original state.

Call sites construct the guard via `RestoreStructs::new` and bind it to a
`let _restore` binding. The guard drops at the end of the enclosing scope, so
no explicit teardown call is needed:

```rust
with_python(|py| {
    let sys_modules = py.import("sys")?.getattr("modules")?;
    let _restore = RestoreStructs::new(&sys_modules);
    // test body — mutate sys.modules freely here
    Ok(())
});
```

When introducing a similar guard for a different `sys.modules` key, apply the
same two-branch `Drop` logic. Name the guard after the key it protects (e.g.
`RestoreMsgspec` for `msgspec`) and follow the same `new`-constructor pattern.

As per the coding guidelines: *global mutable state, lazy singletons,
process-wide registries, and static caches require explicit justification and
reset behaviour for tests.* An RAII guard satisfies the reset requirement
structurally, making it impossible to forget.

### Rust/Python test boundary patterns

The `msgspec` bootstrap path anchors shared state to
`static MSGSPEC_INIT: Once`. Use `OnceExt::call_once_py_attached` for this
implicit serialization rather than adding `#[serial]` to every test that
touches Python or wrapping the bootstrap in an external `Mutex`. The `Once`
guard ensures exactly one thread runs the installer, and `OnceExt` releases the
Python GIL while blocked threads wait. The
`ensure_msgspec_installed_is_safe_under_concurrent_access` test validates the
contract directly: it starts eight threads and asserts an upper bound on
`subprocess.run` calls so the bootstrap can tolerate short-circuiting,
best-effort retries, and concurrent execution without becoming order brittle.
Reserve `#[serial]` for cases where separate test functions must exclude
multiple distinct statics or process-global side effects; the single `Once`
owns the whole `msgspec` bootstrap critical section.

Tests that monkeypatch Python standard-library functions must bind restoration
to RAII guards. `SubprocessRestoreGuard` restores `subprocess.run`, and
`ShutilRestoreGuard` restores `shutil.which`; both carry the `Python<'py>` GIL
token and globals dictionary, then delegate their `Drop` implementation to the
existing restore function. On LLVM, this guarantees cleanup during panic
unwinding, which a final manual `restore_*` call at the end of a test body
cannot provide. Cranelift does not run destructors while unwinding, so a test
that needs cleanup after a caught panic must run under LLVM, for example with
`CARGO_PROFILE_DEV_CODEGEN_BACKEND=llvm`. Name future guards after what they
undo, compose multiple guards in one scope when a test patches multiple
globals, and rely on reverse declaration order to mirror a conventional
`try`/`finally` stack.

### Test helpers and fixtures must be fallible

A test asserts; a helper arranges. Arrangement can fail, so every helper,
fixture, mock installer and behaviour-driven step returns `Result` and
propagates. Only a test body may unwrap because a failure there is the verdict
rather than an unreported accident.

The Whitaker `no_expect_outside_tests` lint enforces this, and it is stricter
than it first appears. Proc-macro attributes are erased before the lint sees
the code, so an rstest `#[fixture]`, an rstest-bdd step and a `#[serial]` test
all read as ordinary production code. Making the function fallible is the fix;
renaming it or suppressing the lint is not.

Two consequences follow for consumers:

- A fixture that yields `Result<T>` must be taken under a distinct parameter
  name, such as `#[from(wolf_document)] document_result: Result<TeiDocument>`.
  Unwrapping into a binding of the same name trips `clippy::shadow_reuse`.
- A step or helper that returns `Result` cannot use `assert!` or `assert_eq!`,
  because `clippy::panic_in_result_fn` denies them. Use `anyhow::ensure!` and
  `anyhow::Context` instead.

Some contexts genuinely cannot propagate. A `prop_compose!` closure must yield
a value, so a fallible `tei-core` constructor inside a proptest strategy has
nowhere to send its error. Those calls go through one named panic boundary,
`tei_test_helpers::ExpectValid::expect_valid`, rather than a scattering of
`expect` calls. Add to that boundary only when the surrounding API forbids
propagation, and state the reason at each use site.

Python scripts embedded in test mocks use C string literals (`c"..."` and
`cr"..."`) rather than `CString::new`. The scripts are compile-time constants,
so the nul check is a fallible step on a value that can never fail it, and
teardown paths running under `Drop` have no way to report the error.

## Spelling policy

Run the spelling gate with:

```bash
make spelling
```

`TYPOS_CONFIG_BUILDER_VERSION` in the `Makefile` pins the
`typos-config-builder` release the gate runs (currently `v0.1.3`). Raise it
together with the regenerated `typos.toml`, never on its own.

It enforces en-GB-oxendict spelling over tracked text. `make markdownlint`
depends on that target, so prose checks cannot bypass the repository-wide
spelling policy.

`typos.toml` is regenerated on every run from the live shared dictionary and
the repository overlay in `typos.local.toml`. Never edit generated entries by
hand; add narrow repository-specific entries to the overlay instead. Because
the dictionary is live, `typos.toml` must never be drift checked in continuous
integration. The builder keeps its downloaded shared base in untracked cache
files and refreshes the local copy only when the published source is newer.

Repository exceptions must protect machine interfaces, formal upstream names,
or exact serialized fixtures. Use the narrowest anchored pattern possible and
explain why it is required. Do not add broad word-level exceptions for prose.
The gate also rejects punctuation-sensitive shared phrase corrections that
single-token spelling scans cannot enforce reliably.

## JSON Schema test helpers

`tei-serde/tests/json_schema_support/mod.rs` holds the validator helpers that
two integration-test files share: `json_schema_behaviour.rs` (the BDD
scenarios) and `json_schema_structure.rs` (the structural body definitions).
Each file declares the module with `mod json_schema_support;`; Cargo does not
build a directory's `mod.rs` as a test target of its own, so nothing else
compiles it.

- `compile_validator(schema)` turns a schema value into a `jsonschema`
  validator and fails with a message naming the problem when the schema is
  itself invalid.
- `collect_validation_errors(errors)` drains a validator's error iterator into
  `ValidationErrorRecord` values (message, instance path and schema path), so a
  test can assert on, or print, every violation instead of the first.

The helpers are for the schema tests only. Compose them as the two files do:
compile the published schema once, validate the serialized instance with
`validator.iter_errors(&instance)`, and pass the iterator to
`collect_validation_errors`. A new schema test file should declare the same
module rather than copy the helpers.

## Documentation tests in CI

Coverage runs through `cargo llvm-cov nextest`, and nextest does not execute
doctests. Without a separate step the examples in the public API documentation
compile nowhere, which is how a broken `tei-test-helpers` example survived on
`main`.

- `make test-doc` runs `cargo test --doc --workspace` with warnings denied.
- `make test` depends on it, so a local test run covers the examples.
- CI runs the step between `make lint` and the coverage action, before the job
  that cannot run doctests itself.
- `tests/workflow_contracts/ci_doc_tests_test.py` asserts the `run:` body
  invokes the target and that the step precedes coverage. It asserts the
  command rather than the step name, because a name-matching contract passes
  with the invocation deleted.
- `tests/workflow_contracts/makefile_doc_tests_test.py` asserts what the target
  does: that `test` depends on it, and that its recipe carries `--workspace`,
  `--all-features` and `RUSTFLAGS="-D warnings"`. Without this half, deleting
  `--all-features` passes every gate while restoring the gap, because the
  feature-gated examples simply stop being compiled. Each assertion was
  mutation-tested by removing exactly the token it protects.

## The test suite runs once per pull request

The coverage action detects a mixed Rust-and-Python project, so the coverage
step runs the Rust suite through `cargo llvm-cov nextest` and the Python suite
through pytest over the `testpaths` in `pyproject.toml`. That run syncs the
`dev` group, so the pinned maturin is present and
`python/tests/test_maturin_build.py` runs rather than skips. No other step runs
the suite: `build-test` used to run that file a second time, and the step was
removed.

- `tests/workflow_contracts/interrogate_gate_test.py` asserts the Python
  docstring-coverage gate. `make lint` depends on the `interrogate` target,
  which runs `interrogate` 1.7.0 through `uv tool run` at `--fail-under 100`
  with `-vv` and `--ext pyi` (so the `.pyi` stubs are covered) and no ignore
  flag, over every directory that holds Python source (`python`,
  `tei-py/python` and `tests`; a new Python directory must be added to
  `INTERROGATE_TARGETS`). The target fails on any `MISSED` row, because
  interrogate rounds its percentage to one decimal and so passes a lone gap in
  a large repository; the contract runs the target against a stub tool to prove
  that, and to prove a failing tool status is kept. It also requires CI to
  install uv before the step that runs `make lint`.
- `tests/workflow_contracts/suite_runs_once_test.py` refuses any workflow step
  that runs pytest, `cargo test`, `cargo nextest`, `cargo llvm-cov`, or `make`
  with no target or a suite target, beside the coverage step.
- Its command reader, `tests/workflow_contracts/suite_commands.py`, splits a
  `run:` body at the shell separators outside quotes, escapes and comments,
  reads a line continuation as a space, and reads each segment's program before
  its arguments. It looks through reserved words such as `then` and `do`,
  subshell parentheses, the wrappers `env`, `timeout`, `nice`, `command` and
  `exec`, and `uv run`, `uvx` and `python -m`, and it reads the string after
  `sh -c` or `bash -c` as a command. `echo pytest`, `echo 'pre;pytest;post'` and
  `make test#notes` are not suite runs, while `make lint&&pytest` and
  `if true; then make test; fi` are.
- The contract also requires an unfiltered `pull_request` trigger whose
  declared `types` keep `opened`, `synchronize` and `reopened`, the unguarded
  coverage step, `python/tests` in `testpaths`, and the build backend's maturin
  pin in the `dev` group. Those are the facts that make coverage run the
  maturin tests, against the backend the wheel build uses, on every pull
  request.
- `make test-doc` and `make test-workflow-contracts` are not suite runs:
  coverage cannot run doctests, and the contracts run without the project
  installed.

## CodeScene coverage publication

Main owns CodeScene. `.github/workflows/coverage-main.yml` is the one
publisher: on each push to `main` it measures coverage, writes the ratchet
baseline, and uploads the report. Pull requests measure coverage in `ci.yml`
and ratchet it against that baseline, but never contact CodeScene. The shared
uploader verifies the `cs-coverage` archive against a committed digest, so the
artefact is pinned. What cannot be pinned is the CodeScene API the tool calls,
and the tool refuses to run when that API's answers change shape. Moving the
call to `main` keeps such a change off every pull request's critical path.

- The pull-request lane sets `with-ratchet: 'true'` and
  `publish-artefact: 'false'`, and holds no CodeScene step, client, host, or
  credential. The rule covers every workflow a pull request can start,
  including local reusable workflows those workflows call and local composite
  actions their steps run, which execute in the caller's job.
- The publisher's check step runs one exact command,
  `echo "available=${{ secrets.CS_ACCESS_TOKEN != '' }}" >> "$GITHUB_OUTPUT"`.
  The upload step runs only when that output is `true` and the ref is
  `refs/heads/main`, and passes the secret straight to the uploader's
  `access-token` input. No `env` block holds the token, because the uploader is
  a composite action that hands its step's `env` to the nested steps it runs.
- The publisher's concurrency group is `coverage-main-${{ github.ref }}`, never
  cancelled. Runs for `main` never overlap, and a newer trigger replaces an
  older pending run rather than queueing behind it. GitHub does not promise to
  start runs in trigger order, so this does not guarantee commit order. A
  manual re-run of an older run keeps its SHA and its run id: it republishes
  that commit's coverage to CodeScene, but replaces no ratchet baseline unless
  the original run saved none.
- Merges made by the Dependabot automerge workflow with `GITHUB_TOKEN` fire no
  push, so they reach the publisher only through a later push or a dispatch.
- A dispatch that replaces a pending push uploads the same or a newer commit.
  generate-coverage saves the baseline only on a push, so the baseline can lag
  by more than one commit until a later push saves it.

`make test-workflow-contracts` holds this shape over the repository's own
workflows and local actions by running `cv005-contracts check`, the shared
contract library in `leynos/shared-actions` (`packages/cv005-contracts`), from
a full commit named by `CV005_CONTRACTS_REF` in the Makefile. A fix to the
rules is therefore a pin bump. The repository's only parameter is `repository`
in `.github/cv005.toml`. The library's own suite proves each rule refuses the
shape it exists to refuse, so this repository keeps no copy of the readers or
the refusal cases. Workflows are read strictly: a duplicate key, or a workflow
declaring both a quoted and an unquoted `on` key, is refused rather than
silently resolved, and a reading failure exits 2 rather than passing. The
remaining contracts in `tests/workflow_contracts` run under pytest in the same
target.

## Workflow pins and Dependabot

Dependabot owns the upgrade of GitHub Actions and reusable workflows, including
calls into `leynos/shared-actions`. Contract tests that assert a caller's exact
commit SHA create a lockstep dependency: every time Dependabot opens a bump PR,
the test fails until a human edits the pinned constant to match. That defeats
the purpose of automated dependency updates and turns a routine bump into a
manual chore.

Contract tests may still verify the *shape* of a reusable-workflow caller. They
must not verify the specific SHA value.

- Do assert the workflow references the correct reusable workflow path.
- Do assert the ref is pinned to a full 40-character commit SHA, not a
  mutable branch such as `main` or `rolling`.
- Do assert the expected `on:` triggers, least-privilege `permissions:`, and
  the inputs the caller relies on.
- Do not hard-code the current SHA value as an expected string. Match it with
  a pattern instead.
- Do not fail a test purely because Dependabot bumped the pinned SHA.

```python
import re

SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def test_uses_pinned_full_sha(caller_step):
    ref = caller_step["uses"].split("@")[-1]
    assert SHA_RE.match(ref), f"expected a 40-hex commit SHA, got {ref!r}"
```

If a workflow's behaviour genuinely depends on a feature only present from a
particular commit onwards, express that as a comment or a changelog note, not
as a test assertion on the SHA string.

## Dependabot grouping for the extension build

maturin (the `uv` ecosystem) and PyO3 (the `cargo` ecosystem) are versioned
independently yet build one extension, so an update to either alone cannot be
built against the other. A multi-ecosystem group, `maturin-pyo3`, defined at
the top of `.github/dependabot.yml` with its own daily schedule and
`open-pull-requests-limit` (Dependabot rejects that key on an entry that joins
a group), puts the available updates for the pair into one pull request. When
both have one, a single CI run builds them together; a bump is not held back
when only one of the two has an update, and a group cannot choose compatible
versions.

An entry that joins a group runs only that group, over the dependencies its
`patterns` take: its own groups, ignore rules and every other dependency are
not processed (cuprum's first run of this arrangement showed it). So `cargo` and
`uv` each have two entries. The group entry, listed first, offers `maturin` for
`uv` and `pyo3`, `pyo3-build-config` and `serde-pyobject` for `cargo` (they
release against one PyO3 generation) and carries no groups. The plain entry is
the stanza as it was, with its own groups (`rstest-bdd` and the catch-all), and
gains an `ignore` of the same names, so the pair is handled once.

`tests/workflow_contracts/dependabot_multi_ecosystem_test.py` holds the shape:
the group is defined with a daily schedule and carries the bound, each
ecosystem has exactly one group entry offering exactly those names with no
groups, the plain entries ignore them, and no other ecosystem joins a group.
Concordat's `dependency-family-contracts` rule (DF-002) accepts a shared
multi-ecosystem group as one way to protect an independently versioned pair,
and reads the first entry that processes each package
(<https://github.com/leynos/concordat/pull/334>,
<https://github.com/leynos/concordat/pull/338>).

## Build standard

`.cargo/config.toml` makes the parallel frontend (`-Zthreads=8`) the default
for every build and adds the `mold` linker on Linux, so a bare `cargo build`
takes both. Cargo applies a single `rustflags` source rather than merging them,
and an assigned `RUSTFLAGS` replaces every source, so each source repeats the
frontend flag and the Makefile restates both flags where it assigns `RUSTFLAGS`
(`test`, `test-doc`, `typecheck`, the `lint` Clippy and rustdoc commands and
the debug build), adding them to any `RUSTFLAGS` the caller exports (setup-rust
exports one in CI). `make release` adds neither standard flag. The Makefile adds
`mold` only when the host and the compilation target are Linux; a `--target`
passed through `CLIPPY_FLAGS` is invisible to Make, so set `CARGO_BUILD_TARGET`
as well when cross-compiling. CI installs `mold` through setup-rust's
`install-mold` input before the steps that run these targets. A local Linux
build needs `mold` on the `PATH` (for example `sudo apt-get install mold`, or
your distribution's package); without it the linker flag stops a linked
`cargo build`, and an empty `RUSTFLAGS` (or `CARGO_BUILD_TARGET` naming a
non-Linux triple) skips it. Bare Cargo behaves differently: it matches the
linker table against the compilation target, so a macOS or Windows host that
targets Linux receives the `mold` flag from the configuration (setting
`CARGO_BUILD_TARGET` to a Linux triple does not bypass that). Assign
`RUSTFLAGS` to override the configuration, or build through the Makefile, which
adds `mold` only for a Linux host. The `mold` flag also needs a GCC driver of
12.1 or newer; with an older GCC, upgrade it or select clang as the linker
driver with `CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=clang`.

`make lint` runs Whitaker with `RUSTFLAGS="-D warnings"` alone and the LLVM
backend selected, because it runs under the toolchain its installer manages and
takes none of the development standard. The recipe puts the user's
`~/.local/bin` (or `XDG_BIN_HOME`) first on `PATH`.

### Cognitive complexity

Cognitive complexity is not gated by Clippy. Clippy's `cognitive_complexity`
scores code after macro expansion, so it counts branching a macro generated,
and neither `Cargo.toml` nor `clippy.toml` enables it. Whitaker's experimental
`macro_aware_cognitive_complexity` gates it at `max_complexity = 9`,
CodeScene's ceiling. `dylint.toml` opts in with
`[whitaker] experimental = ["macro_aware_cognitive_complexity"]`. Fix a finding
by extracting named helpers, never by raising the threshold. A Whitaker suite
installed before the lint existed (v0.2.12 or earlier) does not register it and
silently leaves the gate inactive, so rerun `whitaker-installer --cranelift` to
refresh the suite after updating a checkout.

### Cranelift backend support

The estate standard is LLVM, so LLVM is the default backend here. The Cranelift
selection in `.cargo/config.toml` is commented out; the
`rustc-codegen-cranelift-preview` component stays in `rust-toolchain.toml` for
an opt-in. See the
[concordat decision record](https://github.com/leynos/concordat/blob/main/docs/adrs/adr-0004-cranelift-is-not-part-of-the-rust-build-standard.md),
with review due 14 May 2027. An inherited `CARGO_PROFILE_*_CODEGEN_BACKEND`
variable can still select Cranelift. Cranelift does not run destructors while
unwinding, so under an opt-in no test may rely on a caught panic releasing a
guard; the coverage steps keep selecting LLVM with
`CARGO_PROFILE_DEV_CODEGEN_BACKEND=llvm`.

Whitaker runs on its own toolchain, which the `rust-toolchain.toml` component
does not reach, and `make lint` runs it on LLVM. The Cranelift component is
needed there only for an opt-in: `whitaker-installer --cranelift` installs it,
and the same command upgrades an existing installation. CI keeps passing
`cranelift: 'true'` to the `install-whitaker` action.

### Minimum supported Rust version

`[workspace.package] rust-version` in the root `Cargo.toml` declares the
minimum supported Rust version (MSRV), `1.88`, and every crate inherits it with
`rust-version.workspace = true`. It is the lowest stable release on which
`cargo check --workspace --all-targets --locked` succeeds: with the locked
dependencies, `proptest` 1.12.0 and `trybuild` 1.0.122 require 1.88, and Cargo
refuses 1.87. Raise it when a dependency bump raises that floor. The `msrv` job
in `ci.yml` runs the check on that toolchain from outside the checkout
(`cd "$RUNNER_TEMP"` with `--manifest-path`), because stable Cargo refuses the
nightly-only keys in `.cargo/config.toml` and discovers that file from the
working directory.

### Development build footprint

The development profile sets `incremental = false` and `debug = 0` in
`Cargo.toml`, so a dev build keeps no incremental state or debug information.
To debug, set `CARGO_PROFILE_DEV_DEBUG=true`; to rebuild incrementally, set
`CARGO_INCREMENTAL=1`. `.cargo/config.toml` also sets
`[unstable] embed-metadata = false`, the native Cargo key for nightlies from
2026-07-31.

## Consumer check

`[package.metadata.df12.consumer]` in `Cargo.toml` declares how the crate is
checked as a new dependant would use it: built from its packaged archive, at
`rust-version`, with freshly resolved dependencies. `consumer/canary.rs` is the
program the check builds and runs. It must use the public API and need no
network, credential or fixture.

The check is the `fresh-consumer` action in `leynos/shared-actions`; its README
describes every key. CI runs it in `.github/workflows/fresh-consumer.yml`, on
every pull request that changes more than documentation, and weekly, because a
dependency's release can break a consumer with no change here. A failed weekly
run raises an issue. The check is not required for merging.

## YAML lint

`make lint` runs `make yamllint` and `make actionlint` as prerequisites.
`make yamllint` runs `yamllint --strict` over every tracked `.yml` and `.yaml`
file, reading `.yamllint.yml`, which extends the estate base
`.yamllint-estate.yml` (a verbatim copy of the concordat canon; do not edit
it). The base ignores Helm chart templates (`**/charts/**/templates/`), so a
tracked file there is passed to yamllint but not checked, and a local `ignore`
in `.yamllint.yml` replaces that entry rather than adding to it. Run it from
the repository root, because yamllint resolves `extends` against the current
directory. `make actionlint` checks the GitHub Actions workflows, accepting the
runner labels in `.github/actionlint.yaml`, and runs ShellCheck over their Bash
and `sh` `run:` scripts when it is on `PATH` (it skips PowerShell steps).

Install the tools locally at the versions CI uses:
`uv tool install yamllint==1.38.0`, and the `actionlint` 1.7.12 and
`shellcheck` 0.11.0 release binaries (a package manager's builds can differ and
change what the lint reports). CI installs the same pinned versions with the
`install-yaml-lint` action of `leynos/shared-actions` before it runs
`make lint`. The `YAMLLINT` and `ACTIONLINT` variables name the commands when
they are not on `PATH`.
