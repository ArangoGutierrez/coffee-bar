# Quick start

Three steps: install it, connect your agents, check it is listening.

coffee-bar learns what your agent sessions are doing from agent hooks and from
nothing else: it never polls them, and of the process of a session it only notices
that it has ended. It never writes your settings file for you. Until you connect an
agent, the app runs but no session event reaches it. It looks at what else runs only
if you list apps that may [make room for an agent](#optional-make-room-for-the-agents),
and once at its start if an earlier version left a socket behind, to see whether
somebody still uses it.

Claude Code and Codex take one command each. Cursor takes a block of hooks that you
paste.

## 1. Install

<!--
  RELEASE STATUS. This section and the Status line in README.md are the only two
  places that assert whether a release exists. Keep it that way: the tag flips
  these two and nothing else.
-->
**v0.4.0 is released** as a signed, notarised DMG, and Homebrew builds v0.4.0
from source. That source build is ad-hoc signed, so the app cannot register the
privileged helper: lid-closed mode there is armed from the command line rather
than from the button. To build that source yourself, see
[Building](BUILDING.md). It takes about a minute.

The install through Homebrew is:

    brew tap ArangoGutierrez/coffee-bar
    brew install coffee-bar

The formula lives in a dedicated tap repository,
[`ArangoGutierrez/homebrew-coffee-bar`](https://github.com/ArangoGutierrez/homebrew-coffee-bar),
because `brew tap user/repo` resolves to `github.com/user/homebrew-repo` — a
`Formula/` directory in this repository is not tappable by the conventional
one-argument command.

Homebrew formulae do not write to `/Applications`, so the app lands in the
Homebrew prefix and the install prints the one command that links it there.

## 2. Connect your agents

**One command for each agent.** The app shows them at its first start, and later in
Settings, under **Agents**. Each row says how it stands with that agent and what to do
next, and has a button that copies the command. You run it: coffee-bar writes to no
settings file.

The plugin brings the hooks, so there is nothing to paste. It also
[counts the tokens](#count-tokens) and brings [the tools](#let-an-agent-ask) with which
an agent can ask for the Mac, and a short text that tells it when to use them.

**What the command lets in.** It installs the folder
[`plugin`](https://github.com/ArangoGutierrez/coffee-bar/tree/main/plugin) from GitHub.
The command names no version, so it takes what is on the default branch of this
repository on that day, and so does each update. To stay with one release, name its tag:

- Claude Code: `claude plugin marketplace add ArangoGutierrez/coffee-bar@v0.4.0`, and then
  `claude plugin install coffee-bar@coffee-bar`
- Codex: `codex plugin marketplace add ArangoGutierrez/coffee-bar@v0.4.0`, and then
  `codex plugin add coffee-bar@coffee-bar`

To change that later, first run `claude plugin marketplace remove coffee-bar`, or the
same with `codex`. In Claude Code that takes the plugin out as well.

### Claude Code

Run this in a terminal and start a new session:

```bash
claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar
```

It needs coffee-bar 0.4.0 or later and Claude Code 2.1.355 or later. It finds the app
in `Applications`, in that of the Mac or in your own, or where Homebrew puts it. Without
the app its hooks do nothing and say nothing. The panel tells you when the plugin is on
and does not find the app.

- Its hooks run [`coffeebar hook`](#alternative-wire-it-with-coffeebar-hook), so a
  session ends when its process does.
- It runs two files of its own: a short shell script that finds the app and starts
  `coffeebar`, and `hooks/register.js`, fewer than 40 lines that run inside Claude Code
  itself, in no sandbox, and hand over what each request to the model cost. They can be
  read in a minute. Because of that second file Claude Code says, when it installs the
  plugin, that a hook may approve or rewrite tool calls and that it could not check what
  the hook does. This one does neither.
- If you pasted the hooks by hand before, take them out. Both together still count
  every event once, and start two programs for each. If you ran `claude mcp add`,
  run `claude mcp remove coffee-bar`, or Claude has every tool twice.
- Install it for yourself and not for one project. With `--scope project` the hooks
  work, but coffee-bar reads only `~/.claude/settings.json`. So after each start of
  coffee-bar the panel asks for them until the first event arrives, and a command that
  prints nothing holds the Mac for 1 hour and not for 4.
- After an update of the app, run `claude plugin update coffee-bar@coffee-bar`. To
  take the plugin out, run `claude plugin uninstall coffee-bar@coffee-bar`.

### Codex

Run this in a terminal:

```bash
codex plugin marketplace add ArangoGutierrez/coffee-bar && codex plugin add coffee-bar@coffee-bar
```

Then start a new session, type `/hooks`, and trust those of coffee-bar. To trust a hook
is to let Codex start its program at each event from then on. Codex runs no hook that you
have not trusted, so nothing arrives before that. It was checked with Codex 0.180.0.

- If you pasted the hooks into `~/.codex/hooks.json` before, trust those of the plugin
  first and then take the pasted ones out.
- If the row goes on waiting, type `/plugins` and check that coffee-bar is on. Codex
  keeps that in a file that the app does not open, so a plugin that is switched off
  looks the same as one that has not been used yet.
- If you tried a beta of 0.4.0 that counted Codex on a port, take the `[otel]` lines it
  gave you out of `~/.codex/config.toml`. Nothing listens there any more, and Codex goes
  on sending.
- After an update of the app, run `codex plugin marketplace upgrade`. Codex may ask you
  to trust the hooks again, because a script of the plugin has changed.
- To take the plugin out, run `codex plugin remove coffee-bar@coffee-bar`.

### Cursor

There is no plugin for Cursor. **Copy hooks** beside it copies the block for
`~/.cursor/hooks.json`. If you have that file already, merge the entries into it. With
them, coffee-bar can tell when Cursor works. That was checked with recorded events, and
[not in Cursor itself](#alternative-wire-it-with-coffeebar-hook). Cursor does not report
its tokens on this Mac.

### Or copy the hooks into your settings

**Let coffee-bar write the entries for you.** Open Settings with the gear at the foot
of the panel, or press ⌘, while the panel is open. Under **Agents**, open
**Set up by hand**. Each settings file is listed there with a **Copy hook snippet**
button beside it. Click the one next to `~/.claude/settings.json` and the whole block
is on your pasteboard, ready to merge into the file.

The hooks of Claude Code alone count no tokens. Those of Codex do.

Prefer that button to the block printed below, and not only because it saves
typing. It is generated from `HookHealth.requiredEvents(for:)` — the same
constant the health check reads — so it cannot tell you to wire a set the panel
then reports as missing. It carries the ingest endpoint belonging to the tool
you picked, which is how an arriving payload is attributed to that tool at all,
and it puts the `matcher` key on exactly the events that need one. The JSON
below explains none of that, and a hook config wrong in any of those ways fails
silently: the app sees nothing and the panel still says the file is wired.

**Copy hook snippet never touches your settings file.** It writes to the
pasteboard and stops there. Merging is yours, because that file is yours.

### Or paste the block by hand

Worth doing if you want to read what you are pasting before it goes in, or if
coffee-bar is not running yet. This is the Claude Code block; the button is the
only route that prints the Codex and Cursor ones.

Add these to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "PostToolUseFailure": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "PermissionDenied": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "StopFailure": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "Interrupt": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "curl -sS -o /dev/null --fail-with-body --max-time 5 --unix-socket \"$HOME/Library/Application Support/coffee-bar/ingest.sock\" -X POST --data-binary @- http://localhost/event"
          }
        ]
      }
    ]
  }
}
```

That is eleven hooks. Three take `"matcher": "*"`; the other eight take no matcher.

**Leave `Interrupt` out on Claude Code older than 2.1.335.** An older version
warns about an event it does not know. Everything else works without the entry,
and the health check does not ask for it. It tells coffee-bar that you stopped a
tool call. Without it, a call you stopped looks the same as a long build, so a
silent call holds your Mac for 1 hour at most instead of 4.

**Keep `-o /dev/null`.** It pairs with `--fail-with-body`, which exists to print
the server's error body rather than swallow it — and `curl` prints a body to
standard output, which is where Claude Code looks for a hook's decision. Without
the redirect, an ingest error reaches your agent as something to act on. The
exit status, which is the part `--fail-with-body` is wanted for, is unaffected.

**If your settings file already has a `hooks` key, merge these entries into it.**
Pasting the block whole replaces whatever hooks you already run.

Each entry you add starts delivering its own events. The health check asks for
all of them except `Interrupt` before it reports the install as complete.

### If you wired an earlier version

Versions before 0.4.0 asked for five of these. The panel says when your file lacks
some, and **Show** beside it opens the page that names them. `Interrupt` is named only
there, because Claude Code does not know it before 2.1.335. Copy the snippet again and
add the missing entries. For Claude Code these are six:

| Entry | What it adds |
|---|---|
| `UserPromptSubmit` | The Mac stays awake from your prompt on, and not only from the first tool call |
| `PostToolUseFailure` | A command that fails sends this and no `PostToolUse` |
| `Notification` | The panel shows a permission prompt as soon as it opens |
| `StopFailure` | An API error ends the hold on the turn at once |
| `Interrupt` | So does stopping the agent yourself |
| `SessionEnd` | A finished session leaves the list at once |

Cursor needs two more, `beforeSubmitPrompt` and `stop`. Codex needs one,
`PostModelRequest`, and only to count its tokens.

Without `SessionEnd`, a finished session stays under **Done** for **4 hours**. Its
last event is `Stop`, which leaves the session waiting for your next message, and
such a session takes `blockedTimeout` (14400 seconds), not the 900-second working
timeout. It holds nothing while it waits, so the cost is a stale row. The
exception is a last turn that left a command or a subagent running. That work
ends with Claude Code, and the `curl` line does not say so, so the Mac stays awake
until [the limit for such work](#what-auto-holds-for). With `coffeebar hook`,
below, that hold ends with Claude Code.

### Alternative: wire it with `coffeebar hook`

Every command above is the same long line, and it hardcodes both the socket path
and the endpoint. Codex and Cursor post to a different endpoint, so wiring all
three agents by hand means keeping three long lines apart and getting none of
them wrong. `coffeebar` comes with the app, and `coffeebar hook` reads the
payload on standard input and posts it for you:

```json
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar hook --tool=claude-code"
          }
        ]
      }
    ]
```

Use that same command for every event you wire, changing only the event name it
sits under. After a Homebrew install the program is at
`/opt/homebrew/opt/coffee-bar/CoffeeBar.app/Contents/MacOS/coffeebar`. The health
check recognises this command as well as the `curl` line.

It does one thing that the `curl` line cannot: it says which process the agent is.
When that process ends, so does its session, also when the agent was killed. With
the `curl` line a killed agent holds the Mac until
[the limit on silence](#what-auto-holds-for).

`--tool` takes `claude-code`, `codex` or `cursor`, and it decides which endpoint
the payload goes to. A payload cannot say which agent produced it, so the sender
declares it by choosing the endpoint. An unrecognised name posts nothing rather
than guessing.

Under an agent the command exits 0 whatever happens, and writes nothing to
standard output: an agent reads a hook's standard output as a decision. Typed in
a terminal with a name it does not know, it explains itself and exits 64. When coffee-bar is not
running it drops the payload in silence, because that is the normal state and a
complaint on every tool call would be worse than useless. A refusal is reported
on standard error by its status code and never by its content. Run
`coffeebar hook --help` for the rest. A build from source also makes
`coffeebar-hook`, which is the same hook under its earlier name.

**Measured on the machine that wrote this page**, as the best of 5 runs of 100
posts each against a running coffee-bar: about 8 ms a post, and about 9 ms with
the `curl` line. About 4 ms of either is the cost of starting any process at all.
Your machine will differ, and a loaded machine differs a lot. Measure it rather
than trusting these.

**What has been exercised, and what has not.** All three `--tool` values were
run end to end against a real ingest socket, each with its own recorded payload,
and each arrived under its own origin. Only the Claude Code wiring on this page
and the Codex plugin were exercised as an agent CONFIGURATION. Cursor keeps its hooks
in `~/.cursor/hooks.json` under a flatter nesting, and that has not been run here.

## 3. Check it is listening

The app creates the socket, so start coffee-bar before the next Claude Code
session. If the socket is missing, the plugin and `coffeebar hook` stay silent and
nothing arrives. Only the `curl` line fails, and then Claude Code reports a hook
error on every event.

    ls -l "$HOME/Library/Application Support/coffee-bar/ingest.sock"

That tells you the app is listening. It says nothing about whether your settings
file parses — Claude Code reports that itself, at session start.

Then confirm the assertion behaves:

    pmset -g assertions | grep coffee-bar

While an agent is working you should see two lines: `PreventUserIdleSystemSleep`
named `"coffee-bar is serving"`, and `NetworkClientActive` named
`"coffee-bar is keeping the network up"`. In Settings, under **Power**, the row
**Screen while the Mac is kept awake** is on **Sleeps** unless you changed it, and then
you should see **no** display assertion from coffee-bar. Set it to **Stays on** and a
third line appears while an agent works: `PreventUserIdleDisplaySleep`, named
`"coffee-bar is keeping the display awake"`.

## What Auto holds for

This is about the sessions of your agents. What an agent
[asks for](#let-an-agent-ask) has an end of its own, whatever its session does.

An agent that crashes sends nothing, so under Auto silence ends a hold. With
`coffeebar hook` in the hooks, the end of the agent's process ends it too, within
half a minute. How much silence is allowed depends on the last thing a session
reported:

| The last thing a session reported | On power | On battery |
|---|---|---|
| A tool call started, and `Interrupt` is wired | 4 hours | 4 hours |
| A tool call started, and `Interrupt` is not wired | 1 hour | 1 hour |
| The turn ended and left work running | 4 hours | 1 hour |
| An error or Esc ended the turn, and the one before it left work running | 1 hour | 1 hour |
| A permission prompt opened | 15 minutes | 15 minutes |
| Anything else while the agent works | 15 minutes | 15 minutes |
| The turn ended and nothing is running | No hold | No hold |
| The session opened, and nobody has sent a prompt | No hold | No hold |

- Every event starts the time again, and time the Mac spends asleep does not
  count. When two rows apply, the longer time does.
- Work left running means a command or a subagent on this Mac. A cloud session
  and a monitor do not count. `/clear` and `/resume` leave such work running, so
  the hold goes on with it.
- A turn that ends in an error or with Esc does not say what still runs. Work
  that the turn before it left may be over, so it holds for 1 hour and not for 4.
- When a session has been silent for more than 15 minutes, the panel says under its
  name why it still holds and until when. One that has been silent for longer than the
  table allows says that it no longer keeps the Mac awake.
- A session at a permission prompt is under **Waiting on you** at once, and it stays
  there until its call ends or the agent goes on, because nothing reports that you
  answered. If somebody used the keyboard or the pointer of this Mac after the prompt,
  the call may be running. The hold then goes on as for a tool call, and the panel says
  "asked for permission, maybe answered". An approval from your phone leaves no such
  trace, so that call holds for 15 minutes only. A question from an MCP server is
  treated in the same way until you answer it.
- Codex reports no interrupts, so its tool calls have the 1-hour limit. For
  Cursor, coffee-bar does not follow single calls, so 15 minutes is the limit.
  Neither of them says what a turn left running, so there the hold ends with the turn.
  The [activity bridge](#generic-activity-bridge) has the 1-hour limit when each
  call carries a `tool_use_id`, and 15 minutes when it does not.

## Let an agent ask

Hooks tell coffee-bar that an agent works. They cannot tell it about a build that
goes on after the agent is gone, or about a wait for something on another machine.
For that an agent can ask, and it can read what the Mac has to give before it
starts something large.

### Give your agent the tools

The [plugin](#2-connect-your-agents) brings them to Claude Code and Codex. Without it,
Settings has the lines under **Agents**, **Set up by hand**, with the path of your copy.
For Claude Code it is one command:

```bash
claude mcp add --scope user coffee-bar -- /Applications/CoffeeBar.app/Contents/MacOS/coffeebar mcp
```

Codex takes a table in `~/.codex/config.toml`, and Cursor an entry in
`~/.cursor/mcp.json`. The agent then has three tools:

| Tool | What it does |
|---|---|
| `keep_awake` | Holds the Mac awake for 1 to 240 minutes, for a reason that you see in the panel. The answer says until when, and whether closing the lid still stops the work |
| `release` | Ends such a request as soon as the work is done |
| `power_status` | Says what holds the Mac and why, how much battery is left, what the lid does, and whether there is room for heavy work or the Mac is already busy, hot or short of memory |

The plugin also tells the agent when to use them. For Cursor, or without the plugin,
you can put that into the `AGENTS.md` that it reads:

```text
When work goes on after your turn, such as a long build or a wait for CI, call
keep_awake with the minutes it needs and a short reason, and call release when it
is done. Call power_status before heavy work, and use fewer workers when it says
that the Mac is busy, hot or short of memory. If coffee-bar refuses, tell the user
and do not keep the Mac awake in another way.
```

A request ends by itself after its time. If it names a process, it also ends
within half a minute after that process does. If it names none, it ends with the
program the agent runs in: with Claude Code or Codex when you quit them, and with
Cursor when you quit Cursor, not when you close a chat.

What `power_status` says about the requests of others is in quotes, because it is
text that other programs wrote.

### From a script

The same three things work from a shell:

```bash
/Applications/CoffeeBar.app/Contents/MacOS/coffeebar hold --for 90m --reason "nightly build" --pid $$
```

`coffeebar release ID` ends it, and `coffeebar status` prints the state; with
`--json` it prints what the app sent. Without `--pid` only the time or a release
ends such a request, not the end of the script or of the agent that ran it.

The command exits 0 when it is done, 3 when coffee-bar refuses, 4 when no answer
came that can be used, and 64 for a mistake in the command. A 4 mostly means that
coffee-bar does not run. If it only answered too late, the request may be in force
all the same: the message says so, and `coffeebar status` shows it.

An agent that runs its commands in a sandbox cannot use the command, because the
sandbox keeps it from the socket. It exits 4 and says so. The tools are the way
from there: agents start their MCP servers outside of that sandbox.

### What you decide

- **Off** refuses every request, and so does the battery floor. Both end the ones
  there are. Off also counts while you have switched to On for a while.
- **Revoke** in the panel ends one request and refuses new ones for an hour.
  **Allow** ends that early.
- A request never changes the lid, the floor or the position of the switch. It
  does count as an agent at work, so it can bring up the offer to
  [make room](#optional-make-room-for-the-agents), and with **Quiet everything
  else** on, the apps you listed are slowed down while it lasts and the Mac is on
  battery.

## Optional: make room for the agents

A build on a Mac that is short of memory is slow for everybody. In Settings, under
**Make room**, list the apps that you can do without while an agent works. Open the
app, then pick it from **Add an app**. The list is empty until you do, and no request
to coffee-bar can read or change it. It is an ordinary setting of the app, so a
program that runs as you can, as with every app.

Finder and other parts of macOS cannot be listed, and neither can the terminals,
editors, agent apps and container apps that coffee-bar knows. Agents work in those.
Do not list one that it does not know.

### When memory runs low

macOS says when memory is short. If an agent works then, or has asked for the Mac,
the panel offers to quit the listed apps that you have not used for 10 minutes, and
the cup gets a dot.

- **Quit** asks each app as its own Quit command does. One with unsaved work asks
  you, and stays open until you answer. coffee-bar forces none. After 30 seconds
  the panel names those that are still open.
- **Not now** keeps the offer away for an hour.
- When no agent has needed the Mac for 5 minutes, the panel offers to open the apps
  again, behind your other windows. **Leave closed** forgets them. The offer
  survives a restart of coffee-bar.

These are not offered: the app in front, an app that keeps the Mac or its screen
awake, as a call, a film or music does, and an app that runs an agent, that an agent
started, or that a request names. coffee-bar knows Claude Code, Codex and the Cursor
agent by their programs, and others when they use `coffeebar hook` or make a request.
[What it does not see](ACCEPTED-RISKS.md#making-room-does-not-see-everything-an-app-does-v040)
has the rest.

### On battery

**Quiet everything else** slows the listed apps down while an agent works or has
asked for the Mac, with everything they started. The app in front keeps its speed,
and one that you go to gets it back at once. The others get it back when the work
ends, when you connect power, or when you turn the switch off.

## Optional: lid-closed mode

The three steps above keep your Mac awake with the **lid open**. Closing the lid
still sleeps it: a power assertion does not survive the lid, and overriding it
means changing a system setting. That is the one part of coffee-bar that needs
root, and it is opt-in. Everything above needs none.

**On a signed build, the notarised DMG, it is one button.** Open Settings with the
gear at the foot of the panel and, under **Lid closed**, click
**Arm lid-closed mode**. coffee-bar asks macOS to install a small privileged
helper, and the app itself never elevates: **macOS runs that helper, not
coffee-bar**, and it takes no credentials from you to do it.

**Then go and approve it, because nothing will prompt you.** Open System
Settings → General → Login Items & Extensions and turn coffee-bar on there.
There is no dialog to accept and **no password at any point**. Until you flip
that switch the helper is installed and will not run, and the button reports a
refusal that reads like a bug and is not one. **Then click the button again.**
The first click armed nothing, and the switch alone arms nothing either.

The page then says that the mode is on and until when, taken from what the helper
recorded rather than from the length you chose. **While the hold is on, the
panel and this page show how much time is left.** **Start again** ends it and arms
it for the time that is set now. The screen goes dark as it did the first time, and
sleep is on for a moment in between, so do it with the lid open.

A hold that you armed with `sudo` shows no time, because its record belongs to root.
Whether there is one is something you can ask as yourself:

    /Applications/CoffeeBar.app/Contents/MacOS/coffeebar status

One line of the answer says whether closing the lid puts the Mac to sleep.

**To end it before its time**, use **End** on the same page or in the panel. The helper
stays for the next time.

**To take it away**, use **Remove the helper** there. It ends the
hold first and unregisters second, so your sleep setting is never left changed
with nothing to put it back. **Off does not end it.** Off ends what coffee-bar
itself holds, and this hold belongs to the helper. It also ends when its time is
up, at the battery floor, and when the Mac gets too hot. The panel says for a day
that it ended, unless coffee-bar was closed at that time or since. It gives the
cause only when coffee-bar ended the hold itself: the helper reports none.

**If the lid is shut when it ends, the Mac goes to sleep at once**, also after **End**.
That is so while an agent works, while another app keeps the Mac awake, and after
coffee-bar has quit. With an external display and the charger the Mac stays awake, as it
does when you close the lid there. A closed Mac also stays awake if you end the mode
yourself with `sudo pmset -a disablesleep 0` while another app keeps it awake.

### On an unsigned build

**Also with the disk images of v0.3.0 and v0.3.1.** They have the button, and their app
refuses the answer of the helper that came with them. Once that helper is approved,
expect the window to say that it did not work while the Mac stays awake with its lid
closed all the same, until the time you chose is up. `pmset -g` shows
`SleepDisabled 1` then, and `sudo pmset -a disablesleep 0` ends it at once. **If you
clicked the button twice, only that command ends it.** At the second click sleep was off
already, and that is the setting this helper puts back at the end.

The button works from v0.4.0 on. The helper of an earlier image goes on running after
the update: choose **Remove the helper** once, and then **Arm lid-closed mode**. That
click can take half a minute. macOS may refuse the new helper at first, by a rule it
kept for the old one, and coffee-bar then registers it once more.

**The button copies the command instead**, and says so. A Homebrew install is
unsigned by design: the formula compiles the source on your machine, so the bundle
carries no team identifier and macOS has nothing to pin a helper to. The window
says as much.

Lid-closed mode still works there, by the route it has always had, and **that
route is not deprecated**. It is two commands, because the probe refuses to arm
itself from any directory you can write to — a launchd job runs it as root at
every boot, so a binary somebody else could swap is root persistence:

    sudo install -o root -g wheel -m 755 \
      /Applications/CoffeeBar.app/Contents/MacOS/coffee-bar-probe \
      /Library/PrivilegedHelperTools/coffee-bar-probe
    sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm

With `report` in place of `arm`, the same command says what is held and for how
long, and `revert` ends it.

A Homebrew install does not land in `/Applications`, so take the source path
from Settings, under **Lid closed**, rather than from this page: it asks the running
app where it actually is, and this page cannot.
[How coffee-bar works](https://arangogutierrez.github.io/coffee-bar/docs.html)
explains both routes in full.

## Count tokens

The plugins of Claude Code and Codex report how many tokens each request used, so there
is nothing more to set up. coffee-bar adds the counts up by day, tool, model and
repository, and puts beside them the battery the Mac lost while an agent worked.
**Count tokens** in Settings, under **Tokens**, turns that off.

### What the plugin of Claude Code does not see

It sees what the agent and its subagents ask the model, once the answer is complete. Two
things are not in the counts. Claude Code also makes requests of its own: for a title, for
the prompt it suggests, and for the summary when a session is compacted. It does not show
the plugin those. And a request that you stop, or that fails on the way, ends without a
number for the plugin.

What Claude Code asked for itself was 32,556 of 94,032 tokens in one short session, and
66,452 of 128,271 in one with a `/compact`, measured with version 2.1.358. Most of them
were read from the cache. The rest equalled what Claude Code itself reported, to the last
token.

### Optional: count every request of Claude Code

Its telemetry has all of them, those you stop too. With the lines below, both report, and
no request is counted twice: of each session coffee-bar takes the larger of the two
counts, and adds what Claude Code asked for itself.
[Two limits](ACCEPTED-RISKS.md#token-counts-can-be-invented-and-can-be-missing-v040) are
known. Settings has the lines with your own path in them, under **Agents**,
**Set up by hand**. They go into
`~/.claude/settings.json`. If the file has settings already, leave the outer braces
away, and if it has an `env` block, add the lines inside that one. Claude Code does not
expand `$HOME` or `~` here, so the path has to be written out:

```json
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_LOGS_EXPORTER": "none",
    "OTEL_TRACES_EXPORTER": "none",
    "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL": "grpc",
    "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT": "unix:///Users/YOU/Library/Application Support/coffee-bar/metrics.sock",
    "OTEL_EXPORTER_OTLP_METRICS_INSECURE": "true",
    "OTEL_EXPORTER_OTLP_METRICS_COMPRESSION": "none",
    "OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE": "delta",
    "OTEL_METRICS_INCLUDE_SESSION_ID": "true",
    "OTEL_METRICS_INCLUDE_ACCOUNT_UUID": "false"
  }
}
```

Sessions that you start after that are counted in full, once a minute. The repository
comes from the hooks, so keep the plugin or the pasted hooks.

If your organisation manages the telemetry of Claude Code, or you send it to somewhere
else already, coffee-bar leaves that alone and says so there. The plugin counts all the
same.

### What to know about the numbers

- The panel shows today at its foot. A click on it opens the **Tokens** page of
  Settings, which shows up to 90 days, writes a CSV file, and deletes everything.
- A count goes to the folder its session started in, wherever the agent changes
  to. Work in your home folder has no repository, and neither has a worktree that an
  agent keeps right below it, as in `~/.claude/worktrees`.
- The battery is what the whole Mac lost while an agent worked, screen included.
  It is not what the agent used. On a charger nothing is recorded.
- Counts sent while coffee-bar does not run are lost. The agent does not report an
  error.

## Generic activity bridge

Use `/event/activity` when your own launcher or automation can report agent
activity. This is a generic event interface. It does not install native hooks
for Claude Desktop, ChatGPT, cmux, or another app. Native setup and health
checks remain limited to Claude Code, Codex CLI, and Cursor.

Send metadata only. Keep one stable `session_id` from start to end. These
examples send a start, work, wait, and end signal to the local socket:

```sh
SOCKET="$HOME/Library/Application Support/coffee-bar/ingest.sock"
SID="my-stable-session-id"

curl --silent --show-error --unix-socket "$SOCKET" -X POST \
  -H 'Content-Type: application/json' \
  --data '{"hook_event_name":"SessionStart","session_id":"'"$SID"'"}' \
  http://localhost/event/activity

curl --silent --show-error --unix-socket "$SOCKET" -X POST \
  -H 'Content-Type: application/json' \
  --data '{"hook_event_name":"PreToolUse","session_id":"'"$SID"'","tool_use_id":"build-1"}' \
  http://localhost/event/activity

curl --silent --show-error --unix-socket "$SOCKET" -X POST \
  -H 'Content-Type: application/json' \
  --data '{"hook_event_name":"Stop","session_id":"'"$SID"'"}' \
  http://localhost/event/activity

curl --silent --show-error --unix-socket "$SOCKET" -X POST \
  -H 'Content-Type: application/json' \
  --data '{"hook_event_name":"SessionEnd","session_id":"'"$SID"'"}' \
  http://localhost/event/activity
```

The event names mean session starting, active work, the turn is over, and session
ended.
A start alone does not keep the Mac awake, so report work when it begins.
With a `tool_use_id`, the work holds the Mac for up to 1 hour without another
event. Without one, for 15 minutes. For longer work, send `PreToolUse` again
with the same id before that time is over. `Stop` ends every call at once.
The bridge stores the session ID and optional working directory. Do not send
prompt text, replies, file contents, commands, or other private content.

If an app cannot send task events, click **Keep awake for 30 minutes** in the panel.
The hold ends automatically and restores the previous Off or Auto position.
**End** ends it sooner. A change of Off, Auto and On or a power safety
condition cancels the timer. Valid battery data does not restart a cancelled
hold. Auto can resume when valid data and an active task are present.

## Where to look in the UI

coffee-bar has no Dock icon and no main window. It is a menu-bar app, so after
it starts, look for the cup at the right end of the menu bar, near the clock.
Click the cup to open the panel. Two windows open by themselves: Settings with the
first steps at the first launch, and the countdown at the battery floor.

### The cup does not appear

The app is almost certainly running. On a full menu bar the cup is there and you
cannot see it, and on a MacBook with a notch it is usually behind the notch.

macOS fills menu-bar slots right to left in launch order, so the newest arrival
sits furthest left. On a bar that already carries a dozen items, furthest left is
underneath the notch. Measured on a notched MacBook: coffee-bar's item at x=929
on a 1728-point screen whose notch spans roughly 774 to 954, with a neighbouring
app's item visible at x=1186. The item was fully functional the whole time — a
click at its coordinates opened the panel normally.

First, confirm the app is running rather than broken. This is the question the UI
cannot answer for you:

    pgrep -fl CoffeeBar.app

Output means it is running and the cup is hidden, not missing. No output means it
is not running, and that is a different problem — launch it again.

Then get the item out from under the notch. Any of these works, and the first two
need nothing installed:

- **Quit coffee-bar and start it again.** It rejoins the bar in a different slot.
  Measured on the same machine: a relaunch moved the item from x=929 to x=1016,
  clear of the notch.
- **⌘-drag** any visible menu-bar item a little way along the bar. That reshuffles
  the row and can push coffee-bar out from behind the notch.
- Quit another menu-bar app to free a slot.
- A menu-bar manager — Ice, Bartender — fixes it for good.

`MenuBarExtra` gives an app no say in where its item lands, so there is nothing
coffee-bar can change here. It is documented rather than fixed.

The panel says first whether the Mac is kept awake, and why. Below that are the switch
with Off, Auto and On, whatever needs you, and your sessions in three groups:

| Group | What is in it |
|---|---|
| **Waiting on you** | A session at a permission prompt, or one that an error stopped |
| **Working** | A session whose turn runs, or with a build or a subagent left running |
| **Done** | A session whose turn is over, with the time it ended |

At the foot are the battery, the tokens of today, a gear that opens Settings, and the
power symbol that quits coffee-bar. A dot on the cup means that the panel also holds an
[offer to make room](#optional-make-room-for-the-agents).

Everything that you decide once is in Settings, on six pages. Open it with the gear, or
with ⌘, while the panel is open. A dot beside a page means that something there needs
you.

| Control | Where it lives | What it decides |
|---|---|---|
| Off, Auto, On | The panel | Whether to hold at all. Off is an absolute veto. |
| Keep awake for 30 minutes | The panel | Holds for that long, then goes back to Off or Auto. |
| Start again, End | The panel, while lid-closed mode is on | Whether the mode starts again for the time that is set in Settings, or ends now. |
| Open at login | Settings, under General | Whether coffee-bar starts with the Mac. Off until you turn it on. |
| Screen while the Mac is kept awake | Settings, under Power | Whether a hold covers the screen as well as the machine. |
| Battery floor | Settings, under Power | How much battery a hold may spend. |
| Sleep at the floor | Settings, under Power | Whether coffee-bar sleeps the Mac at the floor when nobody is there. On until you turn it off. |
| Arm lid-closed mode | Settings, under Lid closed | Whether the Mac may stay awake with the lid shut. Signed builds only. |
| Add an app | Settings, under Make room | Which apps coffee-bar may offer to quit or slow down. None until you add one. |
| Quiet everything else | Settings, under Make room | Whether the listed apps are slowed down on battery while an agent works or has asked for the Mac. |
| Count tokens | Settings, under Tokens | Whether the tokens of your agents are counted. |

The Battery floor control ships at 15%.
On battery, coffee-bar does not hold at or below 15%. It releases its holds at
once and asks the helper to restore Coffee Bar's lid setting. This applies in
Off, Auto, and On.

At the battery floor it also puts the Mac to sleep, in Auto and On, but only when
nobody is there. After 5 minutes without a key press or a pointer move it shows a
60-second countdown in the top right corner, then asks macOS to sleep, even if
another app has a wake assertion. Press a key or move the pointer to cancel. The
window then stays for 10 seconds, so that you can still click its button. The
button puts the sleep off for 15 minutes and keeps nothing awake. After a wake,
the 5 minutes start again. coffee-bar learns how long ago the last input was and
nothing about what it was, so macOS asks you for no permission.

**Sleep at the floor** in Settings, under **Power**, turns this off.
The floor then only releases what coffee-bar holds. In 0.3.1 it did no more than
that, so look at your number when you update: an idle Mac now goes to sleep there.
A closed Mac whose lid-closed mode ends at the floor sleeps at once, whatever this
switch says.

macOS can refuse sleep; the panel reports the failure and Coffee Bar tries
again. When the battery cannot be read, the last good reading counts for up to a
minute. After that coffee-bar releases its holds, On goes back to Auto or Off, and
it does not ask for sleep. A failed
helper call has a bounded wait and does not hold up the countdown. While another
user is on the screen, coffee-bar cannot tell whether anybody is there, so it
releases its holds and does not ask for sleep.

The floor applies when you release the slider. Move it up if you want the
machine to sleep sooner, or down if you are beside a charger. The floor governs Off,
Auto and On, and it outranks the choice for the screen: a screen held below the floor
drains the battery faster than the hold the floor has just refused.

Your choices are remembered across launches, and so are Off and Auto. On is not.
