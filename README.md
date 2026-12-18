<p align="center">
  <img src="docs/assets/hero-banner.png" alt="SkyAgent — a voice-first desktop agent with a local Accessibility engine" width="100%">
</p>

<h1 align="center">SkyAgent</h1>

<p align="center">
  <b>Voice-first desktop agent with a local Accessibility engine — native Swift for macOS.</b><br>
  Talk to your Mac. Watch it click. Take over whenever you want.
</p>

<p align="center">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.4-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-0B123C?style=flat-square">
  <img alt="SwiftUI + AppKit" src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-3566F0?style=flat-square">
  <img alt="Voice vi-VN" src="https://img.shields.io/badge/voice-vi--VN%20default-0E9F8A?style=flat-square">
  <img alt="Public source preview" src="https://img.shields.io/badge/status-public%20source%20preview-3566F0?style=flat-square">
</p>

<p align="center">
  <a href="#demo">Demo</a> ·
  <a href="#why-skyagent">Why SkyAgent</a> ·
  <a href="#benchmarks">Benchmarks</a> ·
  <a href="#pipelining-what-overlaps-and-what-cannot">Pipelining</a> ·
  <a href="#multi-window-swarm-parallel-subagents">Swarm</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#voice-and-shared-control">Voice and shared control</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#faq">FAQ</a>
</p>

SkyAgent is a native macOS desktop agent built with SwiftUI and AppKit. It sees your screen with ScreenCaptureKit, streams a plan from a configurable chat-completions endpoint, and executes through a deterministic local Accessibility engine — batching **1–10 actions** per model turn, **executing completed tool calls while the rest of the plan is still streaming**, and verifying changes against a fresh screenshot and AX digest. No Electron, no Python runtime, no ChatGPT/OpenAI account or sign-in step.

On the reference Calculator task it finishes in **3.11 s** (single-turn trace; repeat runs **3.71–3.93 s**), with **1 model call** and a **0.11 s** local action batch. The moment you touch the mouse or keyboard, the agent yields, records what you did, and counts back in after a 6 s idle period + 3 s countdown — or immediately if you tap **Resume now**.

---

## Demo

<p align="center">
  <img src="docs/assets/demo.gif" alt="Animated SkyAgent demo: single-call release harness run of 29 × 41 = 1,189 in 3.11 s with pipelined actions, then shared-control yield, 3-second countdown, and resume with context" width="100%">
</p>

<p align="center">
  <sub>Animated trace from release-harness measurements: Calculator 29 × 41 = 1,189 in 3.11 s · 1 call · type expression + Return + done in one batch · pipelined local actions overlap the stream tail · then shared control yields, counts down 3 s, and resumes with the user's context.</sub>
</p>

## Why SkyAgent

- **Local hands, remote brain.** The model plans; a deterministic executor acts. Element lookup, `AXPress`, value writes, caret restoration, focus synchronization, wait-for-change, and retries all run locally — no extra model round trip to "remember" how to click.
- **Single-shot batches, 1–10 actions.** The first user turn asks for the complete sequence with `done` as the last call in the same batch whenever the screen makes the work deterministic. The reference Calculator run went from **4 calls to 1**, from **16.83 s to 3.11 s** (−81.5%, 5.4× faster), and from **7 button clicks (≈3.15 s) to one `type "29*41" + Return + done` batch (0.11 s, 28× faster)**.
- **Pipelined streaming execution.** A tool call starts executing as soon as its streamed JSON arguments are complete, while later calls are still arriving over SSE. Single-call turns wait for stream close to keep full verification; batches start as soon as a second call proves the plan is a batch. AX outline extraction runs in parallel with screenshot capture. See [Pipelining](#pipelining-what-overlaps-and-what-cannot) for measured overlap and the truncation/interruption guards.
- **Keyboard-first, focus-aware mouse + keyboard.** Prefer typing expressions and shortcuts over clicking controls. Clicking an editable control anchors it so `click → key → type` works in one batch; shortcuts that open a field (Spotlight, new-folder sheet) poll for the focused editable element instead of racing it; modifier-aware `click`/`drag` supports Cmd-click multi-select, Shift-click ranges, and Option-drag. Verified with Calculator `type + Return`, TextEdit `click → ⌘A → AX replace → ⌘S`, Finder `⌘⇧N → type → Return → ⌘O`, and Shift-click range replacement.
- **AX fast path first.** Clicks try `AXPress` on the matched control; typing and selection replacement use `AXValue` + `AXSelectedTextRange` when settable, verify read-back, and preserve the caret. `CGEvent` click/type/key/scroll/drag/hold is the fallback. Fast batches use ~12 ms AX settle and skip per-action digests; single actions keep the full state-change digest.
- **Bounded context.** Only the newest screenshot and newest AX outline stay attached; older images become placeholders, old outlines are stripped, and the turn window is capped at 24 messages. Peak prompt fell from **3,142 to 2,494 tokens** (−20.6%).
- **Streaming end to end.** SSE reasoning, content, and partial tool-call arguments drive the activity platter title (`Thinking…` → streamed intent) and the live connection log while the response is still arriving.
- **Adaptive effort, Low by default.** First turn uses `low` (selectable `instant`/`low`/`medium`/`high`); after a multi-action or AX-verified batch the next verify turn drops to `reasoning_effort: none` with `max_tokens: 900`. Truncated responses escalate and retry at 2,400 tokens.
- **Parallel subagent swarm on multiple windows.** Independent agents each own a window, a screenshot/AX vantage point, a model stream, a history, and a colored overlay cursor. They think concurrently and coordinate over a real-time `send`/`collect` message bus. In the measured Chrome → Excel workflow, two agents produced a live 8-row workbook in **28.97 s wall** vs **54.65 s** summed agent time, using guarded background arrow-key scrolling and append-only row writes (each row pasted once); foreground mouse/keyboard stays serialized because macOS has one hardware pointer. See [Multi-window swarm](#multi-window-swarm-parallel-subagents).
- **User always wins.** Shared control pauses on real mouse/keyboard input, watches and records an action summary, waits 6 s idle, then shows a 3 s countdown with **Resume now**. Synthetic agent events are tagged so they never trigger a self-pause.
- **Vietnamese-first voice.** `vi-VN` is the default on-device recognition locale. Continuous dictation shows partials in the voice orb/transcript, auto-submits on silence, steers a running agent with follow-ups, and supports barge-in over spoken summaries. Stop/resume commands work in Vietnamese and English; TTS picks a Vietnamese or English system voice from the text.
- **Smooth local input.** Drag and hold glide at ~60 Hz with eased motion; scroll emits continuous pixel deltas instead of coarse jumps. A dedicated overlay cursor shows where the agent is acting.
- **Native, account-free UI.** Liquid Glass composer, Blossom orb, activity platter, shared-control countdown, connection log, settings, and onboarding with 7 practice scenes. The welcome hero and practice video poster are **native SwiftUI animations**; there is no bundled ChatGPT promo video, stock image, or sign-in/account step.

## Benchmarks

<p align="center">
  <img src="docs/assets/benchmark.png" alt="Benchmark charts: Milestone 2 vs Milestone 3 for wall time, model round trips, peak prompt tokens, and local action batch" width="100%">
</p>

All numbers below are from the release CLI harness (`--run-task`), one run per task unless noted, on the same machine: **macOS 27, Apple M4, 16 GB RAM, 1920×1080 logical display**, default model `deepseek-ai/deepseek-v4.1-flash-1214` via a configurable chat-completions gateway. Both Calculator runs returned the correct result.

| Metric | Milestone 2 | Milestone 3 (current) | Change |
| --- | --- | --- | --- |
| Calculator task | 29 × 41 = 1,189 | 29 × 41 = 1,189 | same task, both correct |
| Wall-clock time | 16.83 s | **3.11 s** | **−81.5% · 5.4× faster** |
| Model round trips | 4 | **1** | **−75% · 4× fewer** |
| Peak prompt tokens | 3,142 | **2,494** | **−20.6% smaller** |
| Local action batch | ≈3.15 s (7 AX clicks) | **0.11 s** (type expression + Return + done) | **−96.5% · 28× faster** |
| Execution path | 7 `AXPress` button clicks | keyboard-first `type "29*41"` + `Return` + `done` in one batch | no local calculator skill or task-specific hack |
| Provider TTFT | 2.59–3.22 s | 2.23 s | provider-side floor; 2.0–8.2 s observed across session loads |
| Batch limit | 1–5 calls | **1–10 calls**, `done` allowed in the same batch | fewer turns |

Milestone 1 (baseline) was 96.4 s, 14 calls and 12,019 peak prompt tokens on 17 × 23 (including a 9 s user-watch pause). Milestone 2 cut that to 16.83 s and 4 calls by batching AX clicks and compacting history; Milestone 3 removes three round trips and the per-button clicking. The provider's TTFT floor (2.23 s in the reference run) is now 72% of wall time; the win comes from **fewer round trips and near-zero local latency**, not faster inference.

<p align="center">
  <img src="docs/assets/timeline.png" alt="Release harness trace inside the 3.11 s run and task families against the 5 s target" width="100%">
</p>

### Inside the 3.11 s run

| Stage | Wall time | Tokens | What happened |
| --- | ---: | --- | --- |
| Perception + POST | 0.11 s | prompt 2,494 | 1280×720 JPEG + AX outline (overlapped); `effort low`; single-shot instruction |
| Model TTFT | 2.23 s | — | provider queue + prefill; first token at 2.35 s (24 reasoning tokens) |
| Streamed plan | 0.65 s | 195 completion tokens (24 reasoning) | one batch streamed: `type "29*41"`, `key return`, `done` last |
| Local actions + done | 0.11 s | — | AX fast type expression, Return, done in the same batch; display `1,189` |

The prompt is only ~2.5k tokens; the run has no second turn and no confirmation turn.

### Task families

| Task | Result | Wall time | Calls | Notes |
| --- | --- | ---: | ---: | --- |
| Calculator 29 × 41 (reference trace) | `1,189` | **3.11 s** | 1 | type expressions + Return + done; actions 0.11 s |
| Calculator repeat runs (pipelined build) | `1,189` | **3.71–3.93 s** | 1 | 4 actions including All Clear; model output varied 285–348 completion tokens; actions overlapped the stream tail |
| TextEdit replace + save | `SkyAgent fast path` | **3.74 s** | 1 | click → ⌘A → AX type 18 chars → ⌘S; file verified; TTFT 2.04 s |
| TextEdit Vietnamese replace + save | `Xin chào Việt Nam` | **4.52 s** | 1 | AX selected-range replace; file verified; TTFT 2.98 s |
| Finder create "Results" + open | folder created & opened | **4.38 s** | 1 | click → ⌘⇧N → type → Return → ⌘O; folder verified; repeat 4.10 s |
| Finder create "Alpha" then rename "Beta" | folder verified | **9.59 s** | 3 | multi-turn; bounded by provider TTFT per turn |
| Calculator on `zai-org/glm-5.3-flash` (`low`) | `1,189` | **3.60 s** | 1 | model-agnostic; actions overlap stream |

**Model variance is real.** One Finder create+open run before the standard-sheet prompt guidance took 17.18 s across 5 calls because the model chose to inspect the new-folder sheet instead of one-shotting the known shortcut flow. The single-shot contract and predictable-sheet rule reduce that, but provider TTFT per turn (~2.0–2.5 s) still makes cautious multi-turn plans much slower than one-shot plans.

## Pipelining: what overlaps and what cannot

The task graph has hard data dependencies:

```
capture + AX outline → model plan (TTFT) → tool arguments → local actions → next screenshot → next request
```

**Overlapped in the current build**

- **Perception:** AX outline extraction starts while ScreenCaptureKit is still capturing the primary display.
- **Streamed plan → local actions:** as soon as a tool call's JSON arguments are complete, the executor starts that call while later calls are still arriving. Batches (≥2 calls) use this pipeline; single-call turns wait for stream close so they keep full glide and AX digest verification. Tool-call order is preserved while streaming, and if a response truncates after complete calls were already executed, their results are kept and the next turn escalates (`effort` + `max_tokens: 2400`) instead of replaying from the stale screen.
- **Connection prewarm:** the app opens DNS/TCP/TLS to the gateway at launch and reuses one shared `URLSession` pool.

Observed in harness logs (timestamps relative to task start; stream closes at the `Response progress` line):

| Run | Total | Stream closed | Local action logs | Overlap |
| --- | ---: | ---: | ---: | --- |
| TextEdit replace + save | 3.74 s | 3.74 s | 3.42–3.56 s | click → ⌘A → AX replace → ⌘S all ran during the stream tail |
| Finder create + open | 4.38 s | 4.38 s | 3.84–4.38 s | all 5 actions ran during the stream tail |
| Calculator (pipelined repeat) | 3.74 s | 3.74 s | 3.56–3.64 s | All Clear → type → Return before stream close |

**Cannot be overlapped safely**

- **TTFT / thinking:** there are no tool arguments to execute until the model emits them. Sending the next request earlier would use a stale screen or a guessed plan; this is why provider TTFT remains the dominant cost.
- **Dependent GUI actions:** click → type → Return must stay ordered; parallelizing them would race focus and state.
- **Next-turn request:** the next screenshot must show the post-action screen, so a multi-turn task pays another TTFT floor per turn.

**Methodology and caveats.** These are single-run numbers from one machine, intended as an engineering trace, not a statistically rigorous benchmark. Provider TTFT varied from 1.96–3.11 s within these runs and 2.0–8.2 s across the session; model output length and planning choices also vary (temperature 0.2). Under normal provider latency, the deterministic single-turn tasks measured **3.11–4.52 s**; multi-turn or cautious plans exceed 5 s because each extra turn pays ~2 s+ of TTFT.

**Pointer smoothness** (TextEdit, debug `--run-action`, CGEvent tap): a 300 px scroll emitted 14 continuous pixel events over ~0.23 s at 16–17 ms cadence with eased deltas from 5 px down to 1 px; a 0.5 s drag emitted 30 drag events at ~60 Hz and selected lines 61–63; a 0.8 s hold pressed at `T+1.690` and released at `T+2.522` with AX `state_changed = true`.

## Multi-window swarm: parallel subagents

When response latency is provider-bound, wall time can still be cut by doing independent work at the same time. `--run-swarm` runs several subagents concurrently, each on its own real macOS window:

- **Own brain and own view.** Every agent has its own model stream/history, its own window-scoped `ScreenCaptureKit` screenshot (`SCContentFilter(desktopIndependentWindow:)`, captured even when the window is unfocused or occluded), its own window-scoped AX outline, and its own step/token budget.
- **Own visible cursor.** Each agent gets a colored, labelled overlay arrow (blue `browser · scroll`, orange `spreadsheet · paste`, …) drawn over its own window without moving the hardware pointer or stealing focus. Several cursors are visible at once.
- **Shared real-time bus.** `send` addresses a teammate or `*`; unread messages are injected into the recipient's next prompt, and `collect` blocks until a message arrives or all teammates finish. Findings move between agents while both are still working.
- **Generic computer use only.** No XLSX writer, Excel API/AppleScript, Chrome DevTools, browser DOM extraction, or app-specific tools. Agents get the same generic toolkit: window screenshot + AX outline, `click`/`double_click`/`right_click`/`drag`/`scroll`/`type`/`paste`/`key`/`wait`, plus `send`/`collect`/`done`. `paste` is the ordinary clipboard + `⌘V`, temporarily restoring the previous clipboard.
- **One hardware pointer, serialized fairly.** macOS has one real pointer and one keyboard focus. Model streams, capture, AX reading, background AX actions, messages, and overlays overlap; foreground `click`/`type`/`paste`/`key`/`scroll`/`drag` pass through a FIFO `InputArbiter`, and each action briefly activates its own agent window before posting events so input never lands in the wrong app. Plain clicks on standard AX controls run via `AXPress`; page scrolls try native AX page-scroll first, then a guarded background arrow-key path (`CGEvent.postToPid`) only when the target window is the app's own key window, contains an `AXWebArea`, and its focused element is passive web content — never an editable field or control. Background keys are verified by AX-outline change (or a settled pixel change for image/canvas pages); any failed verification, unexpected focus, or no visible effect automatically falls back to foreground smooth scroll. Excel grid cells and Chrome's page editing area stay foreground.

```mermaid
flowchart LR
    subgraph C["browser agent — blue cursor"]
        C1["Chrome window capture + AX outline"] --> C2["own streamed model plan"]
        C2 --> C3["generic GUI actions"]
    end
    subgraph E["spreadsheet agent — orange cursor"]
        E1["Excel window capture + AX outline"] --> E2["own streamed model plan"]
        E2 --> E3["generic GUI actions"]
    end
    C2 <-->|"send / collect"| B["SwarmBus<br/>real-time messages"]
    B <--> E2
    C3 --> A["InputArbiter<br/>FIFO foreground queue"]
    E3 --> A
    A --> H["single hardware pointer + keyboard focus<br/>briefly focuses each agent's own window"]
```

### Measured: Chrome Reels → live Excel table

Setup: a real Chrome window showing a local 12-reel fixture page in an isolated profile, and a real blank Microsoft Excel workbook, side by side. Eight reels are sales (`shop.example.com/product/...`), four are entertainment links. The `browser` agent reads its viewport, sends each sale link/title/caption as structured `sale_link` messages, and scrolls 620 px per viewport. The `spreadsheet` agent writes the header immediately, `collect`s updates, dedupes, and appends **only the new rows** at the next empty cell (rows 2, 4, 6, 8) — every row is written exactly once, like a person adding lines to a sheet as items arrive (17 + 290 + 288 + 279 + 275 = **1,149 pasted characters**; the earlier full-table strategy re-pasted 2,952 characters and rewrote earlier rows every turn). Paste latency itself is a fixed **~0.63 s per call** (mostly the 550 ms clipboard-restore guard), independent of text length.

| Run | Wall time | browser | spreadsheet | Sum of agent durations | Overlap vs serial sum | Result |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| 1 — baseline | **38.81 s** | 34.11 s (6 steps, 20 calls) | 37.82 s (6 steps, 16 calls) | 71.93 s | 33.12 s (~46%) | 8/8 sale rows; foreground scroll; full-table re-paste each turn; saved workbook verified with `openpyxl` |
| 2 — baseline, overlays | **40.96 s** | 36.49 s (6 steps, 20 calls) | 39.98 s (6 steps, 16 calls) | 76.47 s | 35.51 s (~46%) | 8/8 sale rows; both overlay cursors visible mid-run; foreground scroll; full-table re-paste |
| 3 — background scroll | **33.39 s** | 28.68 s (6 steps, 15 calls) | 32.18 s (6 steps, 16 calls) | 60.86 s | 27.47 s (~45%) | 8/8 rows; 16×Down background-key scrolls settled in 0.31–0.35 s; final bottom scroll had no effect, automatically fell back to foreground smooth scroll; still full-table re-paste |
| 4 — current | **28.97 s** | 26.82 s (5 steps, 14 calls) | 27.83 s (5 steps, 15 calls) | 54.65 s | 25.68 s (~47%) | 8/8 sale rows (header + 8 data rows in Excel capture); 4×16×Down background-key scrolls settled in 0.33–0.36 s; each new row pasted once; both agents called `done` |

In run 4 both agents took 5 turns and ended `allDone=true`; per-turn model wall time was **3.55–7.43 s** with **TTFT 2.46–5.28 s**. The speedup comes from both agents paying those provider floors concurrently instead of one after the other; local foreground actions were ~0.1–0.8 s each. The spreadsheet agent finishes in the same turn as the 8th row is written, without waiting for `source_done`. Background-key scrolling is elapsed-time verified against the visible AX outline; the earlier focus-safety test with a focused editable Chrome field skipped the background path and used foreground smooth scroll. These are single-run measurements on one machine with provider TTFT variance, so the 28.97 s vs 40.96 s difference is not a controlled isolated-variable benchmark.

**Reproduce the example** (isolated Chrome profile; open a new blank workbook in Excel and place it at `900,100` with size `1000×830` beside the Chrome window; add `"title"` to the Excel window spec if you have more than one Excel window open):

```sh
open -na "Google Chrome" --args \
  --user-data-dir=/tmp/skyagent-swarm-chrome --no-first-run --no-default-browser-check \
  --force-renderer-accessibility --lang=vi --window-size=860,900 --window-position=40,80 \
  "file://$PWD/examples/reels-fixture.html"
open -a "Microsoft Excel"
.build/release/SkyAgent --run-swarm examples/swarm-chrome-excel.json \
  --max-seconds 120 --harness-log /tmp/swarm.log
```

The example spreadsheet task's direct cell clicks use the measured 1000×830 Excel window geometry (column A ≈ x 78, row pitch ≈ 22.5 px in the 1280×1062 window capture). Keep that layout or update the coordinate hint in the spec; this is ordinary mouse/keyboard driving, not an Excel API.

**What is still limited**

- **Harness only, not composer UI yet.** The swarm engine is exposed through `--run-swarm spec.json`; the single-agent app UI and shared-control pause/hotkey gate are not wired to it. Foreground swarm actions briefly move the real pointer and focus an agent's window — don't use the mouse during a run.
- **Real Facebook Reels were not tested.** No personal Facebook login/session was used. The fixture page exercises the same generic read-and-scroll loop without touching a real account. A real feed may require vision-only reading of video/caption overlays and may vary in layout or scroll behavior.
- **Chrome AX detail needs renderer accessibility.** On the test Chrome build, an isolated instance launched with `--force-renderer-accessibility` exposed 217 web AX nodes including link URLs; default Chrome exposed only 53 toolbar nodes, and `AXEnhancedUserInterface` was not accepted. A vision-only fallback exists but has not been validated on real Reels.
- **Excel editing is foreground.** Excel exposes the formula bar/name box but not grid cells through AX, so cell edits use real mouse/keyboard with clipboard paste (one paste per batch of new rows, ~0.63 s fixed clipboard-restore wait regardless of text length). Background `AXScrollToVisible`-style scrolling was tried and removed because it was nondeterministic.
- **Background keyboard scroll is narrow by design.** Public macOS APIs have no general background mouse-click/typing channel: `CGEvent.postToPid` mouse events did not reach Chrome or a test AppKit app, while keyboard events did. The background arrow-key path is therefore limited to focused Chrome web content with a passive focused element, holds the input arbiter, re-checks focus after capture, verifies visible change, and disables itself for that executor after one no-effect attempt so the exact foreground smooth-scroll path takes over. Pages whose AX outline never changes and whose pixels never settle (e.g. playing video) go to the foreground fallback.

## How it works

<p align="center">
  <img src="docs/assets/architecture.png" alt="SkyAgent architecture: voice and shared control, perception, Deploy LLM streaming, adaptive controller, local AX action engine, verification, UX surfaces" width="100%">
</p>

```mermaid
flowchart LR
    subgraph Input["Input"]
        V["Voice (vi-VN) or typed task"]
        S["Shared control<br/>physical mouse + keyboard"]
    end
    subgraph Local["Local fast loop"]
        P["Perception<br/>capture + AX outline in parallel"]
        E["Action engine<br/>AX fast path → CGEvent fallback"]
        X["Verify<br/>fresh frame + AX digest"]
    end
    subgraph Remote["Streamed model loop"]
        M["Chat-completions endpoint<br/>reasoning + content + tool deltas"]
        A["Adaptive controller<br/>default Low → verify none"]
    end
    V --> P
    P --> M
    M -->|"complete tool calls<br/>execute while streaming"| E
    A --> E
    S --> E
    E --> X
    X --> P
    M -.->|SSE deltas| U["UX surfaces<br/>platter · log · orb"]
```

**Plan → Stream → Act → Verify.**

1. **Perception** captures the primary display as a 1280×720 JPEG (own windows excluded) and extracts an Accessibility outline of the frontmost window — roles, values, and screenshot-pixel coordinates — with the outline read overlapped against the capture call.
2. **The model** receives the newest screenshot, outline, and compacted history, and returns 1–10 `computer` tool calls in one turn. For deterministic tasks the first user turn asks for the complete sequence with `done` last in the same batch. Deltas stream immediately into the platter title and connection log.
3. **Pipelined execution** releases each tool call as soon as its JSON arguments are complete; batches run while the rest of the response streams, in order. Single-call turns wait for stream close and keep full verification.
4. **Adaptive controller** starts at `low` (configurable), then uses `none` with `max_tokens: 900` for verify turns after a batch; truncation retries at higher effort / 2,400 tokens, and carries over already-executed complete calls if needed.
5. **Local action engine** executes each call: `AXPress` / settable `AXValue` / `AXSelectedTextRange` first, then `CGEvent` fallback for clicks, Unicode typing, key combos, scrolling, eased drag, and hold. Click-to-type focus anchoring and shortcut focus waits keep batched keyboard/mouse input synchronized.
6. **Verify** sends a fresh screenshot and built AX state digest before the next turn. `done` ends the run; physical input yields control at the current action boundary.

**Shared control** is a gate on the executor, not a model decision. A listen-only `CGEventTap` observes physical input; synthetic agent events and clicks inside SkyAgent's own composer/platter are ignored. On interruption the overlay cursor hides, the real pointer returns, user actions are summarized (counts only — never typed content), and after **6 s idle** a pill counts down **3 → 2 → 1** with **Resume now**. Any new input cancels the countdown; auto-resume or **Resume now** (`⌥⌘R`) sends the summary with a fresh screenshot so the model adapts.

## Voice and shared control

### Voice — Tiếng Việt by default

- **Recognition:** `SFSpeechRecognizer` continuous one-way dictation layered on the shared microphone tap. Language is selectable in Settings → Input → Voice: **Tiếng Việt (`vi-VN`, default)**, English (`en-US`), or System default. macOS ships `vi-VN` with on-device recognition (`supportsOnDeviceRecognition == true` — checked on the test machine).
- **Interaction:** partial transcripts drive the voice orb and transcript capsule; a finalized utterance auto-submits when idle or steers the running agent when it is working. Barge-in stops TTS and resumes listening.
- **Voice commands:** stop with `dừng`, `dừng lại`, `hủy`, "stop", "cancel"; resume with `tiếp tục`, `tiếp tục đi`, `làm tiếp`, "resume", "continue".
- **Speech output:** completed task summaries are spoken. `NLLanguageRecognizer` picks a Vietnamese or English system voice from the text; the model is instructed to answer in Vietnamese when the user speaks Vietnamese. `--speak-test` prints `SPEAK_START` → `SPEAK_FINISHED` for both languages.

> **Permission note:** Microphone and Speech Recognition are requested through the official APIs the first time voice is turned on. On the headless test machine those two permissions remained `notDetermined`, so live microphone capture was not exercised in the harness; continuous recognition, `vi-VN` availability, language selection, barge-in handling, and TTS were verified separately. Grant both permissions to `SkyAgent.app` on first voice use.

### Shared control, step by step

1. **You touch the mouse or keyboard** during a run → agent yields immediately; real pointer returns.
2. Platter shows **Watching what you do**; your actions are recorded as a compact summary.
3. **Idle 6 s** (configurable in Settings → Input) → pill shows **Resuming in 3… 2… 1…** with **Resume now**.
4. Any user input during the countdown cancels it and re-arms the 6 s idle timer.
5. Countdown completes or you tap **Resume now** → agent continues with your actions summarized plus a fresh screenshot.

Verified live: physical click at `18:43:26.749` → countdown at `18:43:32.753` (+6.004 s) → `Agent resumed.` at `18:43:35.772`; the next turn received `User clicked at (596, 653)` and adapted to the cleared screen. A batched run with interruption still finished `84 × 27 = 2,268` correctly. Synthetic events are tagged and ignored; a 0.6 s grace period after submit prevents the submit keystroke from pausing a new task.

## Quick start

**Requirements:** macOS 26 or newer (deployment target `macOS 26.0`; tested on macOS 27 arm64), Swift 6 toolchain (built with Swift 6.4.2 / `swift-tools-version: 6.2`), and Apple silicon recommended. Screen Recording + Accessibility are required for agent tasks; Microphone + Speech Recognition are needed only for voice.

```sh
./scripts/build-app.sh release   # writes build/SkyAgent.app
open build/SkyAgent.app
```

For development:

```sh
swift build
swift build -c release -j 2      # lower-memory build on 16 GB machines
```

### Configure the model

Open **Settings → Model** to set the chat-completions **Base URL**, **API key**, and **Model**. The default model is `deepseek-ai/deepseek-v4.1-flash-1214`; **Test Connection** verifies the endpoint and lists available models. Any OpenAI-compatible chat-completions endpoint with streaming tool calls and vision input should work.

> **Bring your own key.** No API key is bundled in this repository or its history. Set your chat-completions key in **Settings → Model**, or export `SKYAGENT_API_KEY` (also accepts `DEPLOY_API_KEY`) before launching the CLI harness. Never commit credentials.

### CLI harness

The debug binary exposes the same `AgentRuntime` for repeatable checks and benchmarks:

```sh
.build/debug/SkyAgent --run-task "Use Calculator to clear it and compute 29 * 41. Tell me the result." \
  --reasoning low --max-seconds 60 --harness-log /tmp/skyagent.log
.build/debug/SkyAgent --run-task "In TextEdit, select all text, replace it with 'SkyAgent fast path', and save the file." \
  --reasoning low --max-seconds 35
.build/debug/SkyAgent --run-task "Use Calculator to clear it and compute 29 * 41. Tell me the result." \
  --model zai-org/glm-5.3-flash --reasoning low
.build/debug/SkyAgent --run-actions \
  '[{"action":"key","key":"cmd+shift+n"},{"action":"type","text":"Results"},{"action":"key","key":"return"}]'
.build/debug/SkyAgent --ax-state
.build/debug/SkyAgent --speak-test "Đã xong. Kết quả là 1.189."
.build/debug/SkyAgent --run-action '{"action":"scroll","x":600,"y":350,"dy":400}'
.build/debug/SkyAgent --run-action '{"action":"drag","x":260,"y":180,"x2":480,"y2":210,"seconds":0.5}'
.build/debug/SkyAgent --run-action '{"action":"hold","x":600,"y":350,"seconds":0.8}'

# Multi-window swarm: JSON spec with one entry per agent/window
.build/debug/SkyAgent --run-swarm examples/swarm-chrome-excel.json \
  --max-seconds 120 --harness-log /tmp/swarm.log
```

The unbundled CLI inherits Accessibility and Screen Recording from the terminal that launches it; `SkyAgent.app` requests the same permissions for itself through macOS.

## Permissions and privacy

| Permission | Why SkyAgent needs it | When it is requested |
| --- | --- | --- |
| **Accessibility** | Observe input with a listen-only event tap, press/focus controls, set values, post fallback events | Agent tasks / onboarding permissions step |
| **Screen Recording** | Capture the primary display with ScreenCaptureKit | Agent tasks / onboarding permissions step |
| **Microphone** | Voice input and audio meter | First time voice is enabled |
| **Speech Recognition** | Continuous on-device dictation (`SFSpeechRecognizer`) | First time voice is enabled |

- **No account, no sign-in, no entitlement check.** Onboarding is welcome → permissions → microphone → 7 practice scenes → finish. A legacy saved `account` step from earlier builds migrates directly to the microphone step.
- **No ChatGPT/OpenAI media or login.** The bundled ChatGPT logo, welcome promo video, stock practice video, and stock poster image were removed. The welcome hero and the video-practice poster are SwiftUI/Canvas animations that respect **Reduce Motion**.
- **What leaves your Mac:** screenshots, AX outline text, task text, and compacted conversation history are sent only to the chat-completions endpoint configured in Settings → Model. User-typed content during shared-control pauses is never included in replay summaries — only action counts/descriptions.
- **No TCC bypass.** SkyAgent uses the official permission APIs and shows the system prompts / System Settings links; the user grants permissions manually. It does not modify system settings, inject into other processes, or bypass app entitlements.
- The bundled mark, cursor, flyer, keyboard, and voice cues are original SkyAgent assets; no Skydive/OpenAI artwork or audio is included.

## Screenshots

<table>
  <tr>
    <td width="50%">
      <img src="docs/assets/welcome.png" alt="SkyAgent onboarding welcome with an animated dusk hero, glass composer, and 7/7 AX chip"><br>
      <sub><b>Welcome.</b> Native animated dusk-sky hero (aurora, stars, orbit rings, typing prompt) replaces the old promo video.</sub>
    </td>
    <td width="50%">
      <img src="docs/assets/permissions.png" alt="SkyAgent onboarding permissions step with Accessibility and Screen Recording"><br>
      <sub><b>Permissions only.</b> Accessibility + Screen Recording, then microphone — no ChatGPT login or account step.</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2">
      <img src="docs/assets/practice-video.png" alt="Practice scene with a native animated sunset video poster and 4-bar equalizer"><br>
      <sub><b>Practice.</b> The video-practice poster is a native animated sunset (drifting clouds, birds, bokeh, equalizer), with Reduce Motion support.</sub>
    </td>
  </tr>
</table>

> The onboarding flow, copy, and visuals use the SkyAgent name and original assets. All onboarding media above is generated natively in SwiftUI (no bundled video, no ChatGPT/OpenAI artwork, no sign-in flow).

## Repo layout

```
Sources/SkyAgent/
  App/        lifecycle, AppModel, composer panel, onboarding window, CLI harness
  Design/     design tokens, Liquid Glass, Blossom shape/renderer
  Models/     onboarding steps/copy, composer, task, agent action/tool-call models
  Onboarding/ onboarding model, step views, welcome animation, 7 practice scenes
  Services/   settings, hotkeys, audio, voice STT/TTS, Deploy LLM client,
              screen capture, accessibility, agent cursor, input monitor,
              action executor, agent runtime,
              swarm runtime/bus/executor/cursor overlay/models,
              window catalog and window-scoped context
  Views/      composer, activity platter, notices, settings, notes, log, feedback
  Resources/  app icon, menu-bar assets, cursor, shaders, practice flyer, voice cues
examples/     swarm-chrome-excel.json (two-agent spec) and local Reels fixture
docs/assets/  README graphics: hero banner, demo GIF, benchmark and timeline charts,
              architecture diagram, onboarding screenshots
scripts/      build-app.sh (release/debug .app bundler)
```

## FAQ

**Why is this called a Skydive-inspired native Swift agent?**
SkyAgent is an independent native Swift implementation of a voice-first desktop agent workflow. It is not affiliated with or endorsed by OpenAI; all bundled branding, artwork, and voice cues are original SkyAgent assets.

**Does SkyAgent use a separate realtime model?**
No. Thinking is a streaming chat-completions model; execution is a deterministic local loop (AX fast path + CGEvent fallback). Voice is on-device Apple speech, not a cloud realtime model.

**Can I use a different model or endpoint?**
Yes — Settings → Model accepts any OpenAI-compatible base URL, key, and model with vision + streaming tool calls. The adaptive controller and batching are model-agnostic; effort mapping is sent as `reasoning_effort` when supported.

**Can steps overlap instead of running sequentially?**
Partially, and the safe parts are implemented: AX outline + capture run in parallel, and completed streamed tool calls execute while later calls are still arriving (with truncation and interruption guards). TTFT/planning and next-turn screenshots cannot be overlapped safely because their inputs do not exist yet — see [Pipelining](#pipelining-what-overlaps-and-what-cannot).

**Can multiple agents work on different windows at the same time?**
Yes, in the `--run-swarm` harness: each subagent owns a window, a screenshot/AX view, a model stream, and its own colored cursor overlay; they exchange `send`/`collect` messages in real time. On Chrome → Excel, two agents finished in 28.97 s wall vs 54.65 s summed agent time while the browser scrolled in the background and the spreadsheet appended each new row once. Foreground mouse/keyboard stays serialized through one hardware pointer, so overlapping is in thinking, reading, background AX/keyboard actions, and coordination — not simultaneous physical input. See [Multi-window swarm](#multi-window-swarm-parallel-subagents).

**Can I use it while it runs?**
Yes. Physical mouse/keyboard input immediately pauses the agent into **Watching what you do**; it resumes after 6 s idle plus a 3 s countdown, or immediately on **Resume now** (`⌥⌘R`). Stop/hide stays on `⌘⇧.`, the composer stop button, or double `Esc`. The multi-window swarm harness is not yet connected to this shared-control gate.

**What is still rough?**
Single-run measurements on one M4 machine; provider TTFT varies 2.0–8.2 s with gateway load; model planning/length varies run to run (a cautious Finder plan took 17.18 s/5 calls vs 4.38 s/1 call one-shot); primary-display capture only for the single-agent path; real Facebook Reels and logged-in browser sessions untested in the swarm harness; live microphone capture not yet exercised because Microphone/Speech Recognition TCC stayed `notDetermined` on the test machine; no notarization or license yet.

---

<p align="center">
  <sub>Built with SwiftUI, AppKit, ScreenCaptureKit, Accessibility, CoreGraphics, and Apple Speech. Public source preview — not affiliated with or endorsed by OpenAI.</sub>
</p>
