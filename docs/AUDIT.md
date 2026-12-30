# coffee-bar audit, 2026-12-25

Full application audit for the v0.4.0 release, run on Claude Opus 5.6
(`claude-opus-5-6`). Three auditors worked independently on separate areas. Each
reported its own model ID, and none was told what the others suspected. The lead
session, on the same model, reproduced or re-read every high-severity finding
before it was recorded here.

Base: `f8a6424` on `fix/audit-power-footprint` (draft PR 154). This report does not
repeat what [the 2026-11-04 audit](audit-2026-11-04.md) already fixed.

The question it answers: can a coding agent (Claude Code, Codex, Cursor) use
coffee-bar at will to keep the laptop awake as long as its work needs, let it sleep
when the work is done, and free power and memory that other applications are using?

**Answer: not yet.** Auto protects only part of an agent's working time, an agent has
no way to ask for anything, and nothing here frees memory.

## How to read the findings

| Mark | Meaning |
|---|---|
| Reproduced | Run through the real code or a real artifact during this audit |
| Traced | Followed end to end in source by an auditor and re-read by the lead |
| Reported | Traced by one auditor, not re-read |

## Auto mode

Auto is the default position and the reason the product exists. A replay of five
agent lifecycles through the unmodified `CoffeeBarCore` gave the wrong answer in all
five. The hook payloads behind A1 and A2 were captured from Claude Code 2.1.358.
The same five replays are now tests, `h1` to `h5` in `SessionHold_test.swift`.

| ID | Severity | Finding | Mark | Fixed in |
|---|---|---|---|---|
| A1 | High | **The hold drops when a turn ends with work still running.** `Stop` fires while background commands and subagents continue. Its payload lists them in `background_tasks`; the decoder discards the field, so the session becomes `awaitingInput` and the Mac may sleep under the job. | Reproduced | `c5f5f23`, `0b6ebd6` |
| A2 | High | **Generation is not protected.** `UserPromptSubmit` is absent from the Claude Code hook set the app asks users to install. From prompt to first tool call nothing is held. A text-only turn is never held. This includes turns the agent starts itself. | Reproduced | `395121b` |
| A3 | Medium | **`PermissionDenied` is read backwards.** It fires when the auto mode classifier refuses a call, and the agent carries on. The app drops the hold and shows "waiting for permission". | Reproduced | `c5f5f23` |
| A4 | Medium | **A real permission prompt is invisible.** `Notification` with `permission_prompt` is not wired. The Mac is held for 15 minutes for nobody, and the session never appears under "Waiting on you". | Reproduced | `c5f5f23`, `0b6ebd6`, `395121b` |
| A5 | Medium | **A tool call longer than 15 minutes loses its hold.** `StalePolicy` assumes 600 s is the longest possible call. MCP tools and a raised `BASH_MAX_TIMEOUT_MS` exceed it. | Reproduced | `0b6ebd6` |
| A6 | Medium | An interrupt or an API error sends no `Stop`, so the hold lasts up to 15 minutes after the work ended. `Interrupt` and `StopFailure` exist and are not wired. In a captured run, stopping a running call sent `Interrupt` and neither `PostToolUse` nor `Stop`. | Reproduced | `c5f5f23`, `395121b` |
| A7 | Medium | Sessions live only in memory. After a relaunch, a long tool call is unheld until its next event. The chosen Serving position is lost too, so Off comes back as Auto. | Reported | `2092753` for the position. Sessions stay in memory: see [accepted risks](ACCEPTED-RISKS.md) |
| A8 | Medium | Time asleep counts as silence. A live session can be retired on wake. | Reported | `0b6ebd6` |
| A9 | Medium | Opening an agent, or typing `/compact` at an idle prompt, held the Mac for 15 minutes with nothing to do. Found while proving the fixes above on the built app. | Reproduced | `086b127` |
| A10 | High | **`/clear` and `/resume` drop the hold on work that goes on.** Claude Code stays the same process and its background commands keep running. It reports the end of one session and the start of another. | Reproduced | `06056a6` |
| A11 | Medium | A question from an MCP server looked like a tool call that runs, so an unanswered form held the Mac for up to 4 hours. | Reproduced | `06056a6` |

A9 to A11 concern the fixes for A1 to A8. A review of those fixes confirmed 28 defects,
A10 and A11 among them. All are fixed in `06056a6`, except two that no hook lets
coffee-bar see. Those are in the [accepted risks](ACCEPTED-RISKS.md): work that an
interrupted turn leaves behind, and a tool call whose end is never reported.

## Regressions in PR 154

These must be fixed before that PR leaves draft. All four are fixed on the same branch,
in local commits that are not pushed yet. A second review of those commits found 14 more
defects, and those are fixed too.

| ID | Severity | Finding | Mark | Fixed in |
|---|---|---|---|---|
| R1 | High | **Upgrading from v0.3.1 stops ingest for good.** v0.3.1 leaves its socket file behind. The new ownership check finds no record for it and throws `alreadyServing` on every launch. The panel tells the user to quit a copy that does not exist. `IngestListener.swift`, the `.stale` case. | Traced | `b32e85a` |
| R2 | High | **The battery floor can lock the user out.** At or below the floor on battery, every wake clears the retry limit and asks for sleep again, in every mode including Off, with no warning and no check for a person at the keyboard. Dragging the floor slider past the current charge sleeps the Mac during the drag. Only a charger gets out of it. A test pins this behaviour. | Traced | `445d564`, `2033eb1`, `78db6b6`, `5019826` |
| R3 | High | Nothing tests that the app connects the sleep request. `systemSleep` defaults to `nil`; dropping the argument in `main.swift` disables the feature silently. | Traced | `2033eb1`, `5019826` |
| R4 | Medium | `SECURITY.md` says an unreadable charge keeps a lid hold and cites a test that no longer exists. The code now releases it. | Traced | `cd0d8ad` |

## Review before the merge

Agents that saw only the code, and none of its descriptions, reviewed the whole release,
and then the fixes that came out of it. What they found worth a change is fixed in this
release. The most serious ones: a lid-closed hold that did not end when its record was
gone or unsafe, a battery floor that put a Mac on Off to sleep, and one lost battery
reading that ended every hold. What stays is in the [accepted risks](ACCEPTED-RISKS.md).

## Published release

| ID | Severity | Finding | Mark | Fixed in |
|---|---|---|---|---|
| P1 | High | **The published v0.3.1 disk image carries a helper its own app rejects.** The image matches the published SHA-256. Its `coffee-bar-probe` is signed with the identifier `coffee-bar-probe`; the app requires `com.coffeebar.probehelper`, and the check exits 3. "Arm lid-closed mode" should therefore fail on that build. The click itself was not observed. Later in the audit two ends of a real connection showed that macOS checks the answer only: expect the helper to arm, and the window to say that it did not. Fixed on PR 154, not disclosed anywhere. | Reproduced | v0.4.0 is built with the right identifier, and `release-dmg.sh` checks it. The v0.3.1 image stays as it is, and [QUICKSTART.md](QUICKSTART.md#on-an-unsigned-build) names the way that works with it |
| P2 | High | `pages.yml` deploys any change under `site/`. If `site/latest.json` lands before the disk image is published, every installed copy announces a version whose download link returns 404. | Traced | `339e8fd` |
| P3 | Medium | The disk image is not tied to a commit. `release-dmg.sh` checks neither a clean tree nor a matching tag. The signed v0.4.0 candidate predates `f7b947c`, so acceptance on it would not cover the release. | Reported | `16d8df6` |
| P4 | Medium | `site/terms.html` says the app never installs a helper. False since v0.3.0. It must also disclose that v0.4.0 can sleep the Mac. | Traced | Open. It belongs to the release branch, because the site describes the released build |

## Findings by module

- **CoffeeBarCore**: A1 to A5, A8. The pure decision functions are sound; the inputs
  they are given are incomplete.
- **CoffeeBarIngest**: R1. Framing, deadlines and connection limits read correctly.
- **CoffeeBarShim**: correct, but it ships in neither the disk image nor the Homebrew
  formula, so the documented alternative to `curl` cannot be used. Its successor is
  `coffeebar hook`, and that is in the bundle.
- **CoffeeBarPower**: a rollback or a refused journal whose `pmset` call fails still
  deletes the journal, so `SleepDisabled` can stay on with nothing left to retry it
  (Medium, traced; fixed in `75be84d` and `a86edb6`). `pmset` can also exit 0 without
  changing the setting, so the helper now reads the setting back. Using the command-line route and the registered helper together can
  leave a root daemon polling for ever (Medium, reported). No defect was found in the
  helper peer check or in PID-reuse handling.
- **CoffeeBarProbe**: `revert` does not remove an orphaned watchdog when nothing is
  armed.
- **CoffeeBarGovernorHarness**: test support only, and not in a release build.
- **CoffeeBarUI**: R2, A7. A demoted application stays demoted when the user switches to
  it, and processes it started while demoted are never restored (Medium, reported; fixed in
  `6d625da` and `75674a6`). "Quiet everything else" does nothing until names are set with
  `defaults write`, and the window does not say so (fixed in `9492f85`: Preferences has the
  list).
- **CoffeeBarApp**: R3. It never stops its listener on quit, which is what leaves the
  socket file behind for R1.
- **Tests**: a test process that ends early with exit code 0 reads as a pass. This was
  seen during this work: a test that ran AppKit's mouse tracking loop ended the process,
  and `swift test` still returned 0 with no summary line. `ci.yml` relies on the exit code
  alone (Medium, reproduced; fixed in `a4394da`). Each full run leaves about 20 empty preference files on the developer's Mac;
  12,818 were present. One test signs a fixture with the real Developer ID key on every
  run. Both are fixed in `6520e2b`. Tests hold 25,173 code lines against 6,270 in Sources, much of it matching source
  text.
- **Documentation**: `CONTRIBUTING.md`, `BUILDING.md`, `README.md` and `QUICKSTART.md`
  carry stale version and capability claims. The activity bridge section does not say that
  an event must be repeated within 15 minutes. All corrected.

## Tokenomics: what is now measured

Issue 15 asked for these answers before any design.

| Question | Answer |
|---|---|
| Does `claude_code.token.usage` exist? | Yes, in 2.1.358. The earlier finding that it does not is out of date. |
| Can the exporter use a private unix socket? | Yes, with OTLP over gRPC, a `unix://` endpoint and the plaintext flag. No TCP port is needed. |
| Are the counts right? | One run decoded to 2 input, 4 output, 28,434 cache read and 5,507 cache creation. The command reported the same four numbers. |
| Does it carry personal data? | Yes: account email, user ID and organisation ID are on every data point. They must be dropped at ingest. |
| Codex? | 0.180.0 exports `codex.turn.token_usage` over loopback HTTP only. It refuses a unix endpoint, and the metric has no session ID, so it cannot be tied to a repository. |
| Cursor? | No local source, as already decided. |
| Battery side of the join? | Raw charge in mAh, updated every 60 s. It measures the whole Mac, so it can say what the battery lost while a session worked, not what the session used. |

Built for v0.4.0 on these answers, but for Codex: its hooks say what each request cost,
with the session, so no port is needed. What it does is in
[the quick start](QUICKSTART.md#count-tokens), and what it cannot prevent is in [the accepted risks](ACCEPTED-RISKS.md).

## Enhancements an agent would want

Judged as the agent that would use them, against the three aims: keep the laptop awake
as long as needed, save battery or sleep when possible, and pause or quit applications
that take power or memory the work needs.

| Rank | Enhancement | Aim | Size | Main risk |
|---|---|---|---|---|
| E1 | **Leases.** `hold` with a reason and a duration, `extend`, `release`. The answer says granted, or refused because of Off, the floor or unknown power. Offered as an MCP tool and as a command. | Awake | M | Reverses the read-only decision of issue 9, so `SECURITY.md` changes first |
| E2 | **Power state in `/status`**: source, charge, floor, memory pressure, who holds what and until when. Lets an agent checkpoint before the battery runs out. | Battery | S | Pinned key set |
| E3 | **A Claude Code plugin** that carries the hooks, the MCP tool and a skill. One install command replaces pasting JSON, and it survives a rewritten `settings.json`. | Awake | M | A second install route to keep in step |
| E4 | **Make room.** When memory pressure rises while an agent works, offer to quit applications the user listed, and to reopen them afterwards. Never force. Repair demotion so it covers a whole process tree and ends when the user returns to the application. | Pause apps | M to L | Unsaved work; a polite quit lets the application ask |
| E5 | **End the lid hold when the last agent finishes**, after a grace period. Today only a timer, the floor, heat or a manual action ends it. | Sleep | M | Ending between two turns |
| E6 | **Process liveness.** The shim sends the agent's PID, so a crash clears in seconds and a long call never expires. | Both | M | Choosing the right ancestor |
| E7 | **Show who else keeps the Mac awake.** | Sleep | S | Noise |
| E8 | **Release gates**: no site deploy without a published image, clean tree, tag equals HEAD. | Release | S | A GitHub outage blocks a site edit |
| E9 | **Test clean-up**: no stray preference files, signing test opt-in, fewer source-text guards. | Upkeep | S to M | Losing a useful guard |

### Why an MCP tool and not only a command

Measured with one Claude Code session whose shell commands were sandboxed: an MCP tool
reached a private unix socket and got its answer, and `curl` to the same socket from the
shell failed to connect. A command alone would fail for the agents that are configured most
carefully.

### Why not SIGSTOP

A stopped process frees no memory, cannot answer a memory warning, drops its network
sessions, looks hung to the user, and stays frozen if coffee-bar crashes. This is reasoned
from documented behaviour and was not tested. A polite quit frees CPU, energy and memory,
and a crash of coffee-bar leaves the application closed rather than frozen.

### What demotion reaches today

It lowers only the CPU and I/O priority of processes that macOS lists as applications, and
only on battery. In one snapshot of a multi-process application, the listed process held
about 3% of the CPU time that the application and its helpers used.

## Not covered

- No live sleep, lid, helper, demotion or application-quit test was run.
- Codex and Cursor hook contracts were not checked against their current documentation.
- GitHub release, Pages, tap and Apple account state were not checked by the auditors.
- No mutation testing.
