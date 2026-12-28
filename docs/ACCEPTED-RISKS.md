# Accepted risks

Each entry is a decision, not a gap. Every one carries the reason, the guard that
pins today's behaviour, and the condition that should reopen it.

## The panel can show a refusal that is no longer the reason (audit id18)

**Behaviour.** After the battery floor refuses an On click, the explaining line
can stay on screen when nothing is requesting a hold. The same visible state —
Auto, battery below the floor, zero sessions — reads differently depending on
whether a refused click happened earlier.

**Why accepted.** The line is true about what happened. Suppressing it whenever
nothing requests a hold would also suppress the case it exists for: a user who
clicked On, got nothing, and needs to know why.

**Guard.** The comment of `suppressionAdvisory` in
`Sources/CoffeeBarUI/ServingModel.swift` carries the rationale.
`theBatteryLineLeftOnScreenIsTrueOfWhatHappensNext` in
`Tests/CoffeeBarUITests/ServingModelIngest_test.swift` names the finding.

**Reopen when.** The panel gains room to separate "why your click did nothing"
from "why the machine is not held right now".

## A crash would leave demoted processes demoted until the next start (issue #14)

**Live, and bounded by two opt-ins.** `Sources/CoffeeBarUI/ProcessGovernance.swift` is the
production caller. `ServingModel.refresh()` reconciles on every 30-second tick, and
`Sources/CoffeeBarApp/main.swift` calls `restoreDemotedProcesses()` at launch and again on
`NSApplication.willTerminateNotification`.

**Nothing is demotable until the user lists something.** coffee-bar demotes a process only
while ALL FOUR of these hold: the machine is on battery, at least one agent session is
working or a request is in force, the user has listed an app, and the "Quiet everything
else" switch is on. The list defaults to empty and the switch defaults to off, so a user who
has changed neither carries none of the exposure below.

**Listed apps and what they started.** A listed app is slowed down with every process below
it, because the helpers of a browser do its work. A compiler, a test runner or a container
daemon that no listed app started is not touched. Such work starts in terminals, editors,
agent apps and container apps, so those that coffee-bar knows cannot be listed at all. They
are a fixed list, `ListedApps.protected`. An editor that is not on it can be listed, and then
the compiler that it starts is slowed down with it.

**An agent is known by its program or by its hook.** The process a hook or a request names,
the programs below, whatever those started and whatever started them are left alone, also
inside a listed app. The programs are files with the exact name `claude`, `codex`,
`codex-cli` or `cursor-agent`, and files in the folders that their installers use:
`claude/versions`, `cursor-agent/versions`, `codex-cli/bin` and `Caskroom/codex`. An agent
that is neither is not known, and would be slowed down with a listed app that runs it.

**A process that is started slow.** macOS gives the slow state to every process that a slowed
one starts, and such a process is in no journal. When the work ends, coffee-bar gives the
speed back to those too. It finds them by the process that started them, and by the
*coalition*, the number that macOS gives to all that one app started. That number comes from
a call that Apple does not document (`PROC_PIDCOALITIONINFO`). If it stops answering, a slow
process whose parent has ended stays slow until it ends. An app that was started from a
terminal shares the number of the terminal, so a process that another tool slowed there
while the work ran gets its speed back as well.

**Behaviour.** `ProcGovernor` demotes processes coffee-bar does not own. A
demotion applied to a foreign process is state on THAT process, so it outlives whatever
applied it. If coffee-bar were `SIGKILL`ed, no cleanup of any kind would run, and every
process it had demoted would stay demoted until coffee-bar next started and read its
journal back. For a long-lived process such as a browser that can mean days.

**Why accepted.** Recovery is a journal a later run reads back, decided on 2026-08-05 over
a recommendation panel HARD-DISSENT. The alternative was a supervising process that
outlives the app. That is a second process to install, keep running and keep in step, which
is a larger permanent cost than the window it closes. It is **not** a privilege question: a
supervisor would not have needed root, and an earlier claim that it would was wrong and was
withdrawn.

The exposure is bounded by construction. Darwin background state is a process attribute, so
it dies with the process and never survives a reboot. "Bounded" can still mean days, and
nothing here treats this as solved.

**Guard.** `Tests/CoffeeBarPowerTests/ProcGovernorCrashRecovery_test.swift`,
`aDemotionOutlivesTheSIGKILLedDemoterAndALaterRunUndoesIt`, runs the whole thing: a real
victim, a real second process running the real governor, a real `SIGKILL`, `proc_pidinfo`
proving the victim is still demoted, then a later run clearing the bit.
`Tests/CoffeeBarPowerTests/DemotionCrashPath_test.swift` records the underlying hazard.

**Reopen when.** coffee-bar demotes processes by default rather than by opt-in, or a user
reports a process that stayed slow after a crash, or processes that no listed app started
are reached.

## Making room does not see everything an app does (v0.4.0)

**Behaviour.** What belongs to an app is what the app started. macOS starts some helpers
itself, and to coffee-bar they belong to nobody:

- The pages of Safari and of other apps built on WebKit, and other XPC services. **Quiet
  everything else** slows the app down and not those.
- An app that an agent opened with `open`. If the user listed that app, coffee-bar can offer
  to quit it while the agent still uses it.

Whether an app is in use is a guess too. It counts as used while it is in front and for 10
minutes after, and as busy while it keeps the Mac or the screen awake. A download or an
export in the background that holds neither is not seen.

**Why accepted.** Nothing quits without a click on a line that names the app, and it is asked
as its own Quit command asks it, so it can say what is unfinished and stay open. An app that
is slowed down too little only costs battery.

**Guard.** `Tests/CoffeeBarUITests/MakeRoom_test.swift` holds that a click acts on what it
named and nothing else, and `nothingInTheAppForcesAnotherAppToQuit` that no app is forced.

**Reopen when.** An app is quit without a click, or macOS says who an XPC service works for.

## Work that Auto cannot see (audit v0.4.0)

**Behaviour.** Four kinds of work can lose their hold while they still run:

- A background task started in a turn that is then interrupted, or that ends with an
  API error. Only `Stop` lists background tasks, and neither turn sends one. The input
  of a tool call says it too, and coffee-bar does not read what a tool was asked.
- A tool call of a conversation that is opened, or closed, in a second terminal
  meanwhile, when the hooks are the pasted `curl` lines. Those do not say which
  process they come from, so the start or the end of the one is taken for that of the
  other until the first sends its next event. The plugin and `coffeebar hook` say it.
- A tool call approved from a phone, once it has been silent for 15 minutes. No
  hook reports an approval, and there was no input on this Mac to suggest one.
- Any call that was open when coffee-bar restarted. Sessions are kept in memory
  only, so that call holds nothing until its session sends another event.

**Why accepted.** Each one needs a fact that no hook sends. The other direction is
worse: to hold on a guess keeps a closed laptop awake in a bag for hours. An agent
that knows better can [ask for the time](QUICKSTART.md#let-an-agent-ask).

**What it holds for although it may be over.** The same missing facts cost time in
the other direction, and there a limit on silence is what ends it:

- Work that an earlier turn left running, once a later turn ended in an error or
  with Esc. It may be over, so it holds for 1 hour and not for 4.
- A tool call that another hook or a deny rule refused, and one whose result was
  larger than the 1 MiB that coffee-bar reads. Neither reports an end here, so
  the call counts as running until the turn ends. If the agent dies in that turn,
  the limit for a silent call applies: 4 hours, or 1 hour without `Interrupt`.
- A tool call that began after a turn had ended, without a new prompt, and whose end
  was not reported. It can be the call of a subagent that still works, so the next idle
  prompt does not end it, and the same limit applies.

**Guard.** `Tests/CoffeeBarCoreTests/SessionCalls_test.swift`,
`anInterruptAndAnAPIErrorEndTheTurn`, and
`Tests/CoffeeBarCoreTests/SessionHold_test.swift`,
`aCallBesideAnUnansweredPromptDoesNotHoldForHours` and
`aCountThatNothingConfirmsHoldsForOneHour`, pin today's behaviour.

**Reopen when.** A hook reports an approval, or the tasks an interrupted turn
leaves behind.

## Who waits at a permission prompt is worked out (v0.4.0)

**Behaviour.** Agents report that a prompt appeared. They do not report which tool call it
is for, nor that somebody answered. The panel moves a session out of **Waiting on you**
when the call that asked ends or its agent makes another one. With several calls open it
does so when one of them goes on after somebody has used the Mac. So these come out wrong:

- A long command that was approved leaves the session under Waiting until it ends.
- A subagent that was refused, and that ends without another call, does so until a turn
  ends with no agent left in the background.
- Two prompts stand in line and one is answered, or somebody uses the Mac without
  answering and another call of the session ends then. The session moves to Working
  although a prompt still stands.
- A prompt that belongs to no open call, such as one for a command in the background, is
  over for coffee-bar with the next call of the session that ends or begins.
- An agent that does not say which subagent made a call counts as one agent. The next call
  of any of them then reads as the answer.

**Why accepted.** The panel says "asked for permission, maybe answered" once somebody has
used the Mac, and the agent shows its prompt itself. How long the Mac stays awake follows
rules of its own, and none of these cases changes it.

**Guard.** `Tests/CoffeeBarCoreTests/SessionRow_test.swift`,
`anAnswerEndsTheWaitAlsoBesideACallThatGoesOn`,
`aCallThatEndedBeforeAnybodyCameIsNoAnswer` and
`aTurnThatNobodyTypedDoesNotEndTheWaitOfASubagent`, pin the rule.

**Reopen when.** A hook reports the answer, or names the call that a prompt is for. The end
of a subagent can be heard already, with `SubagentStop`. That needs one more hook in the
plugin and in every block that was pasted, for the second case alone.

## Any program of yours can hold the Mac (v0.4.0)

**Behaviour.** Whatever runs as you, and is not in a sandbox that forbids it, can
ask coffee-bar to keep the Mac awake for up to 4 hours, and ask again before the
time is over. The name and the reason in the panel are what that program wrote.

It can also end the request of another program, or change its time and its reason. A
request is known by its id alone, and `coffeebar status` lists the ids. Two scripts
that both ask under the id `build` share one request, and the first that releases it
ends it for both. Leave the id out, and coffee-bar makes up a new one.

**Why accepted.** Such a program needs no coffee-bar for this: `caffeinate` comes
with macOS and asks nobody. Whoever can release another's request can also quit
coffee-bar. Through coffee-bar the request has a name and an end,
Off and the battery floor win over it, and **Revoke** ends it and refuses every
new one for an hour. A request does not reach the lid, the floor or the position
of the control.

It reaches one thing beside sleep. It counts as an agent at work. On battery, with
**Quiet everything else** on, the apps that the user listed are slowed down for as
long as it lasts, and are put back when it ends. When memory is low, the user is
offered to quit them. The user chose the apps and the switch, no request can add
one, and nothing quits without a click.

**Guard.** `Tests/CoffeeBarCoreTests/LeaseBook_test.swift` holds the limits, and
`offEndsEveryRequestAndRefusesTheNext`, `theFloorEndsEveryRequestForGood` and
`revokeEndsOneAndSaysHowLongItRefuses` hold that the user wins.
`anAgentThatAskedForTheMacQuietsTheOthersToo` pins the effect on the named apps.

**Reopen when.** Requests can do more than these two things.

## Token counts can be invented, and can be missing (v0.4.0)

**Behaviour.** Any program that you run can write to the two sockets and add
counts. Counts that an agent sends while coffee-bar does not run are lost. So are up to 60 seconds of counts when
coffee-bar is killed and does not quit.

Claude Code can report a request twice, through the plugin and in its telemetry.
coffee-bar takes the larger of the two for each session and kind of token. Two cases stay:

- It forgets what it compared when it quits. The telemetry comes once a minute, so up to
  a minute of requests from before a restart can be counted again after it.
- Telemetry without a session ID cannot be compared. It counts until the plugin has
  reported something, and then only for what Claude Code asked for itself. The lines that
  the app prints ask for the ID.

A day is what the clock of the Mac says it is, and counts older than 90 days are
deleted. If the clock is set ahead by mistake, the days that are then too old are
gone, and setting it right brings none back.

**Why accepted.** The numbers inform and decide nothing: no hold, no sleep and no
limit reads them. A program that runs as you can change the file they are kept
in as well. Agents do not repeat what was not delivered.

**Guard.** `TokenLedger` has a limit on the rows of a day, so invented names
cannot fill the disk; `Tests/CoffeeBarCoreTests/TokenLedger_test.swift` holds it.
`itSavesAtMostOnceAMinuteAndOnlyWhatIsNew` holds the interval and the save at
quit. `aRequestThatThePluginAndTheTelemetryReportCountsOnce` and
`Tests/CoffeeBarCoreTests/ReportedTwice_test.swift` hold the comparison.

**Reopen when.** Something in coffee-bar starts to act on a token count.

## The Claude Code plugin does not see every request (v0.4.0)

**Behaviour.** The plugin counts what the agent and its subagents ask the model.
Claude Code also asks for itself: for a title, for the prompt it suggests, and for the
summary when a session is compacted. Those requests are not in the counts. In two short
sessions of Claude Code 2.1.358 that was 32,556 of 94,032 tokens, and 66,452 of 128,271
in the one with a `/compact`. Nor is a request that you stop, or that fails on the way:
it ends without a number for the plugin.

**Why accepted.** The other way is the telemetry of Claude Code, which has every
request. It takes eleven lines that each user merges into a settings file by hand, and
most would not. The plugin takes one command, which they run for the hooks anyway. The
telemetry stays as an option, and adds what the plugin did not see.

A hook on the compaction was tried and left out. Claude Code can pass over a user's
plugin there, and the hook would hand the plugin the text of the whole session.

**Guard.** The window says so beside the counts: `theScreenSaysWhatThePluginDoesNotSee`
holds the words and `whatIsPromisedAboutTheCountsIsOnTheScreen` that they are drawn.

**Reopen when.** Claude Code reports those requests to plugins.

## Codex counts name no subagent (v0.4.0)

**Behaviour.** The hook event in which Codex reports a request has no field that says
whether a subagent asked. All counts of Codex are therefore under `main` in the CSV file.

**Why accepted.** The total is right, and nothing else says who asked.

**Guard.** None. The recorded event is `Tests/Fixtures/model-requests/codex.json`.

**Reopen when.** Codex adds such a field.

## A Codex plugin that is switched off looks like one that waits (v0.4.0)

**Behaviour.** Codex leaves the folder of a plugin in place when the plugin is switched
off, and notes that in `~/.codex/config.toml`. The app sees the folder, so its row says
that the plugin is set up and waiting for a session. Measured with Codex 0.180.0.

**Why accepted.** `config.toml` can hold keys and tokens, and the app would have to
open and parse it for this one answer. The row says to look with `/plugins`.

**Guard.** `aNewSetUpWaitsForItsFirstSession` holds the sentence in the row.

**Reopen when.** Codex says it somewhere else, or people run into it.

## Part of the plugin runs inside Claude Code (v0.4.0)

**Behaviour.** `plugin/hooks/register.js` is code that Claude Code loads into itself. It
is not in a sandbox, and it is handed each answer of the model with the counts. An
update of the plugin can change it. The printed commands name no version, so they and
every update take what is on `main`.

**Why accepted.** Claude Code has no hook that says what a request cost, so nothing
smaller can count one. The file has fewer than 40 lines, imports nothing, and passes on the
name of the model, four numbers, the session, its folder, and the id of a subagent that
asked. A command with a version in it would have to be run again at every release. The
quick start says how to name one.

**Guard.** `theModIsThisTextAndNoOther` compares the whole file with its text, so a change
cannot pass unseen. That shows a change and does not judge it: whoever changes both has to
read them. `theModReadsTheCostAndNothingElse` runs it with a reply that must not be read,
and `theModCanBeReadInAMinute` holds the length.

**Reopen when.** Claude Code gets a hook that reports the cost of a request, as Codex has.

## The public history of `main` carries prose from a live session

**Behaviour.** This repository is public. The history of `main` contains prose
captured from a live Claude Code session, inside a hook fixture. The current tree
is clean. The history is not.

A census on 2026-07-31 measured the shape:

| Commit | State |
|---|---|
| `b319a84` — `main`, `origin/main` | carries the material in a tracked fixture |
| `8c18926` — first branch commit | inherits it from `main`; introduces nothing |
| `2d0f668` — the remediation commit | scrubs the fixture and adds the guard |
| `2d0f668` onward | clean, and verified clean |

**Why accepted.** The exposure is already irreversible. A forge keeps unreachable
objects fetchable by their hash, and every existing clone and fork keeps them
whatever the upstream branch does. Rewriting published history needs a
destructive force-push and still retracts nothing that is already fetched.

The material is four short prose fragments from a permission-denial explanation.
It carries no credential and no key. The real username is a separate concern with
its own guard: the scrubber refuses to emit a fixture containing it, and a test
refuses to let one sit in the tree.

**What was done instead.** `2d0f668` scrubbed the fixture. The redaction guard
now scans every tracked file rather than one fixtures directory, so the same
class of miss fails in the suite instead of shipping. The scrubber learned the
`reason` key, so a re-capture cannot re-emit the same material, and it now has
tests of its own — it had none, which is how the key was missed. The branch
history from the remediation commit onward is verified clean by an all-paths
scan.

**A recommendation panel dissented from this decision.** It argued the branch
rewrite buys nothing while the same material stays public. Carlos read the
dissent and chose this disposition on 2026-07-31.

**Reopen when.** Any of the material turns out to name something sensitive, or
the project moves somewhere the public history of a repository carries more
weight than it does here.
