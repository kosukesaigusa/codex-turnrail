# Development

Run product commands from the repository root. The Swift package in `app/` builds the settings app and account router. The separately installed ChatGPT app supplies its signed official Engine and Code Mode Host.

## Prerequisites

- Apple silicon macOS 14 or newer with Xcode command line tools and Swift 6.
- The official ChatGPT app at `/Applications/ChatGPT.app`, matching `upstream.toml`, for routing verification and account operations.
- Python 3.12 or newer, uv 0.11.3, and just 1.51.0.
- Node.js 22, pnpm 10.34.5, and actionlint 1.7.11 for formatting and workflow checks.
- GitHub CLI for release automation and an Apple Development identity for signed local packages.
- The Rust toolchain specified in `engine/codex-rs/rust-toolchain.toml` for reference-source dependency checks and upstream preparation. Product builds do not compile Rust.

Install the locked formatting dependencies:

```sh
pnpm --dir engine install --frozen-lockfile
```

## Commands

| Command                                             | Purpose                                                     |
| --------------------------------------------------- | ----------------------------------------------------------- |
| `just build-app --jobs 2`                           | Build both Swift executables in release mode.               |
| `just test-app --jobs 2`                            | Run core and app tests with isolated fixtures.              |
| `just test-tools`                                   | Test product tooling and retained upstream tooling.         |
| `python3 scripts/format.py --scope app --check`     | Check Swift formatting.                                     |
| `python3 scripts/format.py --scope tooling --check` | Check Python, Just, Markdown, and workflow formatting.      |
| `just lint-workflows`                               | Validate GitHub Actions definitions and calls.              |
| `just lint-docs`                                    | Lint product Markdown.                                      |
| `just metadata-check`                               | Validate versions and the generated compatibility contract. |
| `just storage`                                      | Check the development free-space reserve.                   |
| `just finish`                                       | Clean generated Rust and Swift build artifacts.             |

Tests remove inherited `CODEX_TURNRAIL_ROOT` from the child environment. The invoking shell retains its environment. Tests use synthetic credentials and local fixtures; a skipped optional runtime fixture is not integration evidence.

The router memory regressions keep one WebSocket open for 256 prewarm requests, consume 1,024 large events before response completion, and reconstruct saved history 512 times inside one long-lived autorelease pool. They measure process physical-footprint growth with a 96 MiB reserve for allocator reuse and concurrent fixtures. The tests also verify that returned event data, persisted history, and account bindings remain usable after temporary objects are released. They use synthetic data and local sockets.

Large-history tests exercise image-bearing requests above 64 MiB on both transports, continuation on an existing connection, bounded reconstruction on a new connection, and repeated streamed fingerprints. CI runs the memory suite separately from the other app tests to reduce contention with timing-sensitive process fixtures.

Authentication tests inject protocol responses to verify repeated reads, bounded refresh, and identity, workspace, and expiry checks. The official Engine protocol fixture uses a synthetic credential file in an isolated home and verifies that repeated process launches do not rewrite it. Automated tests do not modify Keychain access permissions. Disabling interactive Keychain operations does not reliably suppress access-control modification dialogs; do not use such modifications as an unattended test fixture.

Account lifecycle tests inject a clock and inspection services to verify continued bound requests during metadata outages, authentication-only renewal, removal and rejection invalidation, and independence from a concurrent slow quota check. Loopback HTTP tests verify a fresh quota request per selection, a shared waiting budget, cancellation on timeout, and continuation with unknown quota. These tests use an isolated registry and synthetic tokens, without Keychain or real-service requests. New-turn selection and cold initialization still require successful authentication and model validation; optional quota failures do not authorize using unverified credentials or unknown model capabilities.

## Official Engine routing fixture

Build the helper, then run the opt-in fixture with the supported official installation:

```sh
just build-app --jobs 2
just test-integration /Applications/ChatGPT.app "/absolute/repository/app/.build/release/CodexTurnrailRouter" /absolute/review/runtime-verification.json
```

Use the actual repository path and a new report path. The fixture verifies OpenAI signatures and pinned app/CLI identities before execution. It uses an isolated `CODEX_HOME`, synthetic credentials, the native router, and a mock model. The real official Engine and Host execute Code Mode and approval decisions. The report requires thirty passing scenarios: a routed turn through the stdio bridge, scheduled automation routing, app-tool task creation and follow-up routing, Code Mode, account switching, automatic titles, compaction, Goal continuation, Goal resumption, interrupted-session resumption, approval acceptance, approval rejection, automatic transport recovery, recovery on a new turn, native HTTP web search, recovery from an expired idle connection, a model response after 181 seconds of silence, cancellation during that wait, the Engine's own idle timeout, recovery from a connection-limit rejection, recovery from expiry during an active response, HTTP transport recovery, HTTP content validation, tool-result recovery, POSIX receive-cancellation recovery, pre-send cancellation recovery, server-error recovery, service-unavailable recovery, mailbox steering, and the desktop startup command. Recovery fixtures require unchanged account binding despite a priority change and a marker command executed exactly once, including a disconnect after tool dispatch but before response completion. HTTP tests exercise exhaustion of the Engine's WebSocket retry budget, another interruption on HTTP, terminal service and policy refusals, and the next turn. Connection expiry is tested after response creation, partial assistant text, tool dispatch, and completed tool results. Each case must reconnect on the bound account, preserve known context, and execute its marker once. Repeated connection-limit errors for the same request remain terminal. Waiting tests use real loopback transports, including 65 seconds of HTTP silence beyond Foundation's usual request timeout, and require exactly one upstream inference, including when the Engine times out. Cancellation is checked on both transports. The bridge scenario runs in its own process before the other official Engine tests; both stages must produce their own evidence. The fixture takes at least four minutes. Existing user hooks must also run without changes to their files. It also binds those results to the tested official binaries and router hash.

The Goal fixture starts an ordinary turn in a persistent isolated thread, changes folder priority, then uses `thread/goal/set` to start automatic work. The real Engine pauses the Goal through Code Mode, resumes it through the public API, and completes it through Code Mode. Both automatic turns must carry the `goal` trigger, retain the completed turn's account, and leave the user's prompt-hook marker unchanged. A subsequent ordinary turn must run that hook and use the new priority. Unit tests also cover durable inheritance across restart, immutable bindings, missing same-thread completion, failed turns, unsupported triggers and request kinds, and title/child routing validation.

The interrupted-session fixture stops a live turn, restarts the isolated router and Engine, and resumes the saved thread using the desktop's empty `resume_interrupted_task` request. It tests both retained and absent router history. The new turn uses the folder selection made for its first request and retains it if priority changes afterward. Tests also cover missing thread context, concurrent admissions, request rejection, and compaction before the first model request.

The bridge fixture also submits scheduled and manually started heartbeat and standalone automation turns with untrusted `additionalContext.automation_run` records through the official Engine. Each turn must use its selected folder account even when priority changes during inference. The same fixture starts a separately sourced task and sends it a follow-up using the two app-tool triggers, with the destination folder account fixed across priority changes. Unit tests cover exact request, context, and trigger matching, Engine rejection, text-input hooks, compaction, steering, and child-account inheritance.

The mailbox fixture completes a real Code Mode command, starts an isolated child with scripted local model responses, and delivers its message while the parent response is open. A commentary boundary makes the official Engine close that response before `response.completed` and continue with the new message in the same turn. Changing folder priority at that boundary must not change either agent's bound account. The parent must retain the command result and execute the marker exactly once. Socket regressions cover cancellation on WebSocket and HTTP, reject the cancelled inference on the other transport, and retain those decisions across restart. A failed parent still cannot authorize child inference.

The HTTP content fixture compares identical SSE bodies sent directly to the official Engine and through the native router under standard, missing, and noncanonical media-type declarations. Both paths must complete with restored tool results, one marker execution, the same bound account, and unchanged credentials. Non-SSE JSON and HTML bodies must fail with sanitized diagnostics; empty responses and interrupted SSE framing retain existing transport recovery.

The receive-cancellation test injects Foundation's recorded POSIX `ECANCELED` into a synthetic upstream stream after a completed tool result. The signed official Engine must finish on the same bound account after a priority change, preserve the tool result, and execute the marker only once. A separate local-close case must stop after one upstream request without running a tool. The pre-send cancellation test checks recovery only when submission has not started, including a real Engine run after a completed tool result. A simulated send with uncertain delivery and a deliberate local close must remain terminal. Unit tests also reject cancellation from sends, probes, deadlines, and disallowed WebSocket close statuses.

The service-error test rejects an inference after a completed command with actual HTTP 500, 502, 503, and 504 responses, missing optional reason codes, flat SSE errors, and the documented `server_error` and `server_is_overloaded` classifications. The signed official Engine must recover on both transports, retain the original account after a priority change, preserve the tool result, and execute the command once per turn. It also recovers a remote compaction overload on the bound account. A persistent HTTP server error must stop after the configured single Engine retry, while policy and unclassified errors stop after one request. A one-second `Retry-After` must separate rejected and retried requests. Unit tests cover HTTP dates, cancellation, invalid and excessive delays, conflicting permanent errors, private field states, bounded archives, and corrupt or linked storage. A corrupt diagnostic archive must not block valid Engine recovery. All relayed errors and saved diagnostics exclude private server messages, headers, and account details.

This command does not restart the desktop app or send real-account inference. Official UI browser behavior, account refresh, and real-service response handling require separate checks.

The startup-command fixture runs the exact desktop invocation with closed stdin and compares the complete JSON with the direct official Engine. It requires success without a Turnrail registry, unchanged synthetic credentials and user configuration, original structured configuration errors and exit codes, and explicit sign-out that removes only the fixture credentials. Malformed client arguments must retain the official failure. This scenario is mandatory in the runtime evidence used by CI and packaging.

The official Engine tests also execute the desktop startup RPC sequence: `initialize`, `initialized`, `configRequirements/read`, and `config/read`. They compare the router with the direct official Engine using an isolated home and an unavailable registry, require the original configuration without routing overrides, preserve official validation errors, and reject task creation, inference, commands, and configuration writes. Reading startup settings must leave credentials and user configuration unchanged.

The local executor test extracts the CLI settings from the production launch command and starts the signed official Engine with `exec-server --remote`. A loopback registry receives exactly one authenticated registration using synthetic credentials and returns an explicit denial. The test requires that denial to remain an official Engine error, without opening the Turnrail registry or changing credentials and configuration. This verifies the executor entry point; live dot connection and desktop UI checks remain separate.

## Development app and signed package

To run Settings from the build directory:

```sh
CODEX_TURNRAIL_ROUTER_PATH="$PWD/app/.build/release/CodexTurnrailRouter" app/.build/release/CodexTurnrailApp
```

A missing helper, invalid official installation, or invalid signature is an error. App and Engine version differences from the release reference do not block launch. Account operations use the official Engine. **Open Codex** starts its router and Engine only after the existing ChatGPT app has exited.

Build a signed app in a new output directory:

```sh
just package /absolute/output/directory 'Apple Development: Your Name (TEAMID)' /Applications/ChatGPT.app
```

The command builds `CodexTurnrailApp` and `CodexTurnrailRouter`, adds the app resources and license notices, signs both executables and the app, verifies routing against the finished helper, and saves a build manifest and runtime report. It never copies or re-signs official executables. Success requires every step; a partial output is not a verified package. Existing apps are never overwritten.

The release workflow calls the same packaging script with `--ci`, which requires an actual GitHub Actions runner and uses a 5 GiB preflight reserve. It downloads and verifies the pinned official app for its isolated fixture. Signing, notarization, and uploaded-ZIP integrity checks still run for every release. See [Releases](releases.md).

The bridge test has a two-minute limit, and its separate verification stage allows three minutes including compilation. The combined official Engine scenario test has an eight-minute limit, and its stage allows ten minutes including compilation. On timeout, interruption, or failure, the verification command interrupts the active stage's isolated process group, allows up to 15 seconds for the development command to release its lock, then terminates remaining group members and reaps the command before returning. Failed or incomplete scenarios never produce a runtime verification report.

Do not replace an installed Turnrail package while its router is serving ChatGPT. Restarting the official app is a user-coordinated step. Account assignments and shared conversation history remain in their existing stores.

## UI screenshots

Render production SwiftUI views using isolated demo accounts:

```sh
TURNRAIL_SCREENSHOT_DIRECTORY=/absolute/review-directory just test-app --filter SettingsScreenshots
```

The opt-in renderer writes `folders.png`, `folders-reordered.png`, `folders-version-differs.png`, `accounts.png`, and `available-resets.png` at double resolution. It uses a temporary registry and injected readers without real credentials or network requests. Inspect the results before replacing documentation images.

## Storage policy

Heavy local commands share a repository lock, require at least 30 GiB of available space before starting, and use canonical build directories. Swift commands reject package and scratch-path redirection. Reference Engine commands select `dev-small`, disable incremental compilation, and reject conflicting profiles and output paths.

The reserve is a preflight threshold, not a disk-usage limit. Save logs and packages outside `app/.build` and `engine/codex-rs/target`. After all development processes end, run `just finish`, including after failures. Cleanup removes generated Swift artifacts and uses `cargo clean` only when a Rust target directory exists. It works below the reserve and preserves source, credentials, diagnostic archives, and packaged apps. Verify that an interrupted process has stopped before removing its stale lock.

## Upstream updates

`upstream.toml` records the reference official app and its exact bundled CLI version. The reference source pin is independent. Hourly app monitoring prepares release-reference PRs, and CI verifies the Swift router with the new signed official app. It does not update or compile the reference tree in `engine/`.

From a clean committed worktree, `just sync-upstream rust-vX.Y.Z` fetches the recorded base and requested release, prepares uncommitted source changes, updates provenance and lockfiles, and reports conflicts without publishing. It does not stage, commit, push, or move branch/tag refs. Review the reference-source diff and run the affected reference checks. Reference-source updates do not change the app release reference. For an official app update, change `[app]`, run `just metadata-write`, and validate the official runtime and affected product checks. A source tag or version match alone does not prove official UI compatibility.

The retained `build-engine`, `check-engine`, `test-engine`, `lint-engine`, `fix-engine`, and `build-runtime` commands are reference-source development tools. Follow `engine/AGENTS.md` when using them. They are not prerequisites for building or distributing Turnrail.

## Continuous integration

Workflow display names use `[🔍CI]` for validation, `[🚀CD]` for releases, `[🔧Util]` for monitoring or manual utilities, and `[♻️Reusable]` for shared jobs. Filenames identify automation calls; changing display names does not rename those identifiers.

CI classifies changed inputs using `scripts/ci_changes.py`. All changes receive static checks. Tooling changes add Python tests. App, router, packaging, or compatibility changes add Swift tests and the official Engine fixture. Reference-source changes add source and dependency policies. Product CI does not compile the reference Rust Engine. Manual benchmark workflows remain separate and can still compile it when explicitly dispatched.

The required gate accepts only successful checks or skips explicitly authorized by the change plan. Candidate runtime reports are retained as Actions artifacts. Real credentials, signing certificates, and desktop restarts are not needed for PR tests. Official UI, real-account behavior, signing, notarization, and installation remain separate validation stages.
