# The windows of coffee-bar: settings in pages, a panel that starts with the sessions

**Date:** 2026-12-28
**Release:** v0.4.0 (decided by Eduardo, 2026-12-28)
**Base:** `e543e0f` (`docs/release-v0.4.0`)
**Replaces:** decision D4 of `2026-08-06-preferences-window-design.md` (one scrolling
page) and the two questions of the first run (issue #52)

## 1. Why

Eduardo, 2026-12-28: "our settings (preferences) has grown too large [...] we need to
compartmentalize, similar to claude desktop settings, and while in that, let's work on
the UI/UX of the entire app." Two days before: the user should "track usage and running
/ done / waiting for input sessions", and "I want to reduce the amount of actions users
need to do after installing".

Measured on the base, drawn with a test fixture, in points:

| Window | Content | Window | What is wrong |
|---|---|---|---|
| Preferences | 1,665 at 420 wide | 560 | Six subjects on one page, more explanation than controls |
| Panel | 698, nothing running | none | Version, updates and three buttons take the lower third. Only waiting sessions are listed, working ones are a count |
| First run | 682 | 560 | Repeats Preferences, then asks two questions that have good defaults |
| Tokens | a window of its own | 440 | A fourth place to look |

## 2. Goals, non-goals

Goals:

1. A person finds a setting by its page, and every page fits the window at its default
   size, with its explanations folded.
2. The panel answers three questions without a click: is the Mac kept awake and for
   whom, which session needs me, what is finished.
3. The first run is one short page with one kind of decision.

Non-goals: new settings, new measurements, another colour or icon, search in the
settings (six pages need none), a split of `ServingModel`.

It is a failure if a promise that a window makes today is gone, if a warning gets
quieter, or if anything about when the Mac sleeps changes.

**Nothing changes about when the Mac sleeps.** Keys, defaults, limits, the helper,
`CoffeeBarPower`, `CoffeeBarProbe` and the floor logic stay as they are. The countdown
window at the battery floor is not touched. The windows need six small additions, and no
more:

1. A session remembers how its last turn ended: finished, stopped by the user, or failed.
2. A session remembers when its turn began. `stateEnteredAt` starts again after each prompt.
3. The model publishes whether sleep is switched off for the whole Mac
   (`machine.sleepDisabled()`, read at each refresh, as `coffeebar status` does on request).
4. `/status` gets `waiting` and `done`, the sizes of those two groups in 5.1. `attention`
   keeps the meaning it had in 0.3.1, because programs may read it. `coffeebar status` says
   "2 working, 1 waiting for the user, 1 done", so that it agrees with the panel.
5. A stored "newer version" is dropped when it is not newer than the running one. Today the
   app can announce, right after an update, the version that is running.
6. The lid command that an unsigned build copies has the chosen time in it. Today it does
   not, and the helper falls back to 8 hours.

## 3. Approaches

| | Trade | |
|---|---|---|
| Sidebar with six pages, native controls | Most work: the view files and the tests that read them are rewritten | **Picked by Eduardo** |
| Tabs across the top (`TabView` in the `Settings` scene) | Least code. Not what was asked for, and a table of tokens gets no more room | Not offered |
| One main window with an overview and the settings | Everything in one place. coffee-bar has no main window on purpose, and the panel would say the same things twice | Not offered |

For the panel: **A, sessions first** (picked) against B, three counts (always small, but
does not say which session waits). For tokens: one page in the settings (picked) against
a window of its own. For the first run: agents only (picked) against keeping both
questions.

## 4. Settings

Name: the window and every current document say **Settings**, as macOS has since version
13. The title bar already does. Entries of older releases in the changelog keep the old
word. (My call.)

A fixed sidebar, 170 wide, and the page beside it. Default size 680 x 500, at least 600 x
400, resizable. The pages use native grouped forms: a row has its name, one grey line
below it and its control at the right. The window opens on the page that was asked for,
else on the page that was open last while the app runs, else on General.

| Page | Symbol | In the sidebar at the right |
|---|---|---|
| General | `gearshape` | a dot while a newer version is known |
| Agents | `terminal` | |
| (line) | | |
| Power | `bolt` | |
| Lid closed | `laptopcomputer` | the time left, while a hold is on |
| Make room | `square.stack.3d.up` | |
| (line) | | |
| Tokens | `chart.bar` | |

Any page also gets a dot while a warning belongs to it. The dots and the warnings of the
panel come from one list (5.2), so they cannot disagree. A dot is said to a screen reader
("Needs attention").

### 4.1 Rows

The grey lines are new and short. The full sentences of today stay, word for word unless
they name a place that moved, under **More about this** at the end of the page, closed
when the window opens. A short line may leave something out. It may not say anything that
the full sentence limits.

**General**

| Row | Grey line | Control |
|---|---|---|
| Open at login | Adds one file to your LaunchAgents folder. Switching it off removes the file. | switch |
| Updates | the status line and the last check, as today | Check now |
| Version `x` | Apache-2.0, no warranty | link Terms |

More: `launchAtLoginNote`, `UpdateCheck.intervalNote`. The interval is not only in the
fold: "Looks when it starts, at most once a day. Installs nothing." stands in the row,
because a period that the user cannot see breaks "no hidden durations".

**Agents**

The rows of `YourAgents` with their marks, lines, commands and buttons, unchanged. The
button for tokens opens the Tokens page. Then a row **Set up by hand** ("Hook files,
requests from agents, and a full token count.") that opens a page of its own with a way
back; it holds what `AgentsByHand` holds. More: `AgentText.intro`,
`AgentText.whatThePluginIs`, `TokenText.ownRequests` where it applies.

Two sentences are not folded and stand above the rows, because whoever runs the command
lets this happen: "The command installs a plugin. At each event of a session it starts a
short program that tells this app. coffee-bar writes to no settings file."

**Power**

| Row | Grey line | Control |
|---|---|---|
| Screen while the Mac is kept awake | The Mac stays awake either way. | menu: Sleeps, Stays on |
| Battery floor | On battery, coffee-bar stops keeping the Mac awake at this charge. | `FloorSlider` |
| Sleep at the floor | In Auto and On, if nobody has used the Mac for 5 minutes. You get 60 seconds to cancel. | switch |

The two durations come from `FloorSleepGate`, not from the sentence. More:
`floorSleepNote`, `powerScopeNote`.

**Lid closed**

First a status block, always there. The first line that applies:

| State | Words | Buttons |
|---|---|---|
| The helper is asked | as below, with a spinner | all off |
| A hold with a known end | On. The Mac stays awake when you close the lid. Where macOS does not say that sleep is off: Lid-closed mode was started, and macOS does not confirm that it is on. Below it the bar with its line as today | Start again, End |
| Sleep is off, no known end, helper registered | Sleep is switched off on this Mac. It stays awake with the lid closed. | End |
| Sleep is off, no helper registered | the same, and `turnSleepOn` with the command | none |
| Off, helper registered | Off. The Mac sleeps when you close the lid. With a display in use and power: Off. With this display and power, closing the lid does not put the Mac to sleep. | Arm lid-closed mode |
| Off, signed build, no helper yet | the same, and `explanation`: macOS will not run the helper until you approve it | Arm lid-closed mode |
| Off, any other build | the same, and `explanation` with the command. Where the program is not installed yet, the command that installs it stands before it | Copy the command instead, which copies both then |
| Whether sleep is off cannot be read | that it cannot be read | Arm, and End while a helper is registered |

The answer of the helper (`helperLine`, else `lidHoldEnded`) stands below the buttons, and
the advice about a stale helper below that. Neither is folded. Then:

| Row | Grey line | Control |
|---|---|---|
| How long | Used the next time it starts. On a build without the helper: Part of the command. | menu |
| Helper | Installed. It runs as root, only for this. | Remove the helper |

The menu has 30 minutes, 1, 2, 4, 8, 12 and 24 hours, and the stored value where that is
another one, so no stored choice is changed by looking at it. The helper row is there while
a helper is registered. More: `lidClosedSummary` where it applies, `powerScopeNote`.
Whether this build may register a helper is read from its signature once per start, not
each time the view is made.

**Make room**

Row **Quiet everything else** (the name of today, its caption as the grey line) with a
switch; then the list of apps with Remove, **Add an app**, and the caption of
`ListedAppsView`. No fold.

**Tokens**

Row **Count tokens** ("Counts only, on this Mac, for 90 days. No prompt and no answer.")
with a switch; notices; then what `TokenDetailsView` shows: the period, the total, the
battery line, tools, repositories; **Export CSV…** and **Delete all token counts…**. More:
`whatIsKept`, `batteryNote`, `ownRequests` where it applies. The page may scroll: the
table is as long as the list of repositories. `TokenDetailsWindow` is removed.

### 4.2 Going to a page

`ServingModel` keeps `settingsPage`. Everything that opens the window sets it first: the
gear (leaves it as it is), the tokens in the panel, a warning in the panel, a newer
version, the first run (Agents). The window that is already open changes its page.

## 5. The panel

300 wide (260 today). From the top:

1. **Status.** The cup, a headline, and why.

   | First that applies | Headline | Why |
   |---|---|---|
   | Held, for a set time (On inside, so it is asked first) | Keeping the Mac awake | For 22 more minutes |
   | Held, On | Keeping the Mac awake | You switched it on |
   | Held, sessions at work | Keeping the Mac awake | 2 agents are working |
   | Held, a request and no session at work | Keeping the Mac awake | An agent asked for it |
   | Held, only a session at a prompt | Keeping the Mac awake | An agent asked for your permission |
   | Held, only work that a failed turn left | Keeping the Mac awake | An agent left work running |
   | Not held, sleep is off, a lid hold with a known end | Keeping the Mac awake | Lid-closed mode is on |
   | Not held, sleep is off | The Mac stays awake | Sleep is switched off on this Mac |
   | Battery at its floor | The Mac may sleep | Battery at its floor, 10% |
   | The battery cannot be read | The Mac may sleep | The battery cannot be read |
   | Off | The Mac may sleep | Switched off |
   | Wanted, but macOS did not take it | The Mac may sleep | macOS did not take the hold |
   | A turn runs, and it was silent for too long | The Mac may sleep | An agent has been silent for too long |
   | Else | The Mac may sleep | No agent is working |

   The order is the one of `cause`, which `coffeebar status` uses too, so both give the same
   reason. With the screen held too, the line ends in ", screen on". Whether sleep is off
   and cannot be read counts as not off here, as in `coffeebar status`.
2. **Off, Auto, On.** As wide as its three words: a segmented control of SwiftUI does not
   stretch on macOS 14, and the drawing had it as wide as the panel.
3. **Warnings**, all of them and not only the first. See 5.2.
4. **An offer** to make room, or to open apps again. As today.
5. **Sessions**, in one list with three headings, each only while it has rows.
6. **Agent requests**, as today.
7. **Lid closed**, while a hold is on: as today, in a block. The answer to a button that
   was pressed here stays after the block is gone, until the panel closes, as today.
8. **Keep awake for 30 minutes** or **End (22 min)**, when the model offers it.
9. **Foot:** the battery with its symbol, "1.2 M tokens today" (opens the Tokens page; with
   ", not counting" while the switch is off; absent when nothing was ever counted), the gear
   (Settings), the power symbol (Quit coffee-bar). The two symbols are as bright as the
   headline and 15 % larger than the words beside them: Eduardo could hardly see them in
   candidate 9. They have a tooltip and a name for a screen reader; Command-comma and
   Command-Q work as today.
10. **Last line:** "Version 0.4.0 · Apache-2.0 · no warranty". It keeps two decisions of
    Eduardo that the drawing left out: the running version is on every surface (D5 of
    2026-08-06), and the licence line links to the terms.

A newer version is a line above the foot with **Show** (General). "Check now", the last
check and "no newer version" are in General only. This takes back the button that issue
#29 asked for in the panel; Eduardo approved the drawing without it. Also gone from the
panel, and on the Tokens page: battery used while working, the share read from the cache,
and the three repositories with the most tokens.

### 5.1 Sessions

Every open session is in exactly one group, the first that applies:

| Group | Which | Below the name | At the right |
|---|---|---|---|
| Waiting on you | at a permission prompt | asks for permission | how long |
| Waiting on you | the same, and somebody has used the Mac since | asked for permission, maybe answered | how long |
| Waiting on you | its last turn failed | stopped by an error | how long |
| Working | its state is `working`, or it holds the Mac | "in the background" where only that is left; "silent for too long to keep the Mac awake" where the hold ran out | how long the turn runs |
| Done | its turn is over | "you stopped it" where that is so | the time it ended |

Waiting and Working have the longest first, Done the newest.

Nothing reports that a prompt was answered. A session keeps the calls that were open when
the prompt came, each with the subagent that made it (`AgentSession.prompt`). The call that
runs a subagent is not one of them: it asks for nothing and stays open for as long as the
subagent works. A call goes on when it ends, or when the same agent makes its next one,
because a call that was refused with a remark reports no end. The wait is over when

- every one of the calls went on, or
- one of them did, and somebody had used the Mac since the prompt.

A prompt of a subagent in the background outlives the turn, until a `Stop` lists no agent or
the user presses Esc. A new turn does not end it, because a subagent that reports back starts
one too. A session that has work of an earlier turn in the background and stands at a prompt waits, although the hold names the background.
The status of the panel and the numbers in `/status` count by these groups, and `working`
leaves out a session whose hold ran out. What this gets wrong is in `docs/ACCEPTED-RISKS.md`.

Changed after the review of the branch: the approved text moved a session to Working as soon
as somebody had used the Mac since the prompt. The click that opens the panel is such a use,
so whoever looked for the sessions that wait found them at work. Input alone now changes the
words of the row, and the hold as before, and not the group.

"Done" is new for a finished turn. Today that session stands under "Waiting on you" with
"waiting for you", like one that is stuck at a prompt. A session that only started, or is
over (`done`, `failed`, `stale`), is not listed. After `/clear` or `/resume` a new session can
have taken over work of the one before, and then it is Working, "in the background".

A hold through more than 15 minutes of silence keeps the line that says why and until when,
below the row of its session. `longHolds` therefore becomes a line for each session instead
of at most three sentences and "and N more".

Names come from `SessionLabel.rowNames` over all rows together. A name that is too long for
one line, as with two agents in one worktree, takes a second one and breaks only at a space.
The list is as high as
its content up to five rows with names of two lines, then it scrolls; the panel never grows
past that. With no row at all: "No agent session is open."

The dot on the menu bar icon and what it means stay as they are.

### 5.2 Warnings

One list in the model, each entry with a short line, and a page or none.

| Today | In the panel | Show opens |
|---|---|---|
| `hookAdvisory`, some hooks missing | "Some hooks for Claude Code are missing." | Agents, Set up by hand, where the full sentence and the snippet are |
| `hookAdvisory`, nothing set up and never heard | "Claude Code is not connected." | Agents, where the command is |
| `hookAdvisory`, the plugin is off and never heard | "The plugin in Claude Code is switched off." | Agents, where the command is |
| `hookAdvisory`, heard, and its own file has no hooks | none: they are somewhere else, and Agents says "Connected." | |
| `hookAdvisory`, a plugin that does not find the app | short | Agents, because a plugin has no file to change by hand |
| `staleHelperPanelAdvisory` | as today, without "See Preferences" | Lid closed |
| `suppressionAdvisory` | whole, only where it says more than the status: On was refused or released, and the control went back | none |
| `lidHoldEnded` | whole | none |
| `sleepRequestError` | whole, with its command | none |
| `ingestAdvisory` | whole | none |
| notices of the token count | short | Tokens |

A warning without a page is never shortened.

Changed while it was built: the approved table sent every hook warning to **Set up by hand**.
Somebody who has connected nothing needs one command, and that is on Agents.

## 6. First run

The sheet on the settings window stays, with its two ways out and its rule (shown once, and
"Ask me later" brings it back at the next start). It has:

1. one sentence;
2. the two sentences about the plugin that also stand on the Agents page, unfolded;
3. the three agent rows;
4. what holds without a question, in the words of the settings in force, because someone who
   updates sees this sheet too: "On battery, coffee-bar stops at 15% and then puts an idle
   Mac to sleep, after a warning. The screen may sleep. Change this in Settings, under
   Power." With the switch off or the screen on, the sentence says so.

The two questions, their sentences and their tests go.

## 7. What must still be true

- No colour carries a meaning alone. The advisory treatment stays in `AdvisoryRow`.
- The window has the colour of coffee and not the blue of the system, as the panel has. It is
  the accent colour in the bundle (`assets/art/accent`), because no view can colour the
  selection of a sidebar. Added after candidate 10, where Eduardo asked why the pages were
  blue. "Terms" is a button for the same reason: a bare link stays blue.
- `prefers contrast`, dark and light, VoiceOver names on every symbol without words, all
  controls by keyboard.
- The window becomes a regular app while it is open and an accessory after, as today.
  With `TokenDetailsWindow` gone, one window decides that.
- The panel closes when it opens the settings.
- macOS 14 is the oldest version; the build also has to pass on Swift 6.1.2.
- No third-party code, no network code in a view, no write to a settings file of an agent.

## 8. Tests

Sentences and decisions are plain values and are tested as such: the page list, status
and why for every row of the table in 5, the group of a session for every state, warnings
with their page, the values of the menu for "How long", the six additions of section 2. The
guards that read view source
move with what they guard; a guard is dropped only with the decision behind it, and the
commit names both. New: a test
that hosts every page and the first run at the default size and compares the height of the
content with the window. It does so for the states that a user meets in a normal day:
nothing set up, all agents connected, a signed build with a hold on, a signed build without a
helper, and an unsigned build. With a warning on the page, or for Tokens and Set up by hand,
the page may scroll. A window that kept its smaller frame from 0.3.1 has to come up at least
600 wide.

## 9. Documents

README, `docs/QUICKSTART.md`, `SECURITY.md`, the release notes and the acceptance list of
0.4.0, the pages of the site and the entry for 0.4.0 in both changelogs name the new pages. `SECURITY.md`
also lists `waiting` and `done` where it lists what `/status` answers.
Tests hold them against the titles in the code.

## 10. The hardware checks

A candidate 9 is built from the result. A row that passed on an earlier candidate counts
for it only where `git diff` shows that the code behind the row is the same. Every row that
looks at a window is run again. The battery rows go on with candidate 8 in the meantime.

## 11. Left to the builder

File layout (a file for each page is expected), `List` in a stack or
`NavigationSplitView`, exact paddings, the wording of the short forms where this document
gives none.
