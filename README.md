<p align="center">
  <img src="assets/art/github/readme-header-1600x400.png"
       width="800"
       alt="coffee-bar — a cup glyph beside the coffee-bar wordmark">
</p>

# coffee-bar

A macOS menu-bar app that binds the sleep assertion to agent session state.

Coffee Bar keeps your Mac awake while a coding agent is working. When the agent
waits for **you**, it releases its hold so macOS can apply its sleep policy.
The screen still sleeps on its normal schedule.

<!--
  RELEASE STATUS lives in exactly one place: the line below. Every other
  sentence in this repository is written to stay true whether or not a release
  exists, so the tag flips ONE line here plus the install note in
  docs/QUICKSTART.md. Before adding a second status claim anywhere, change this
  one instead.
-->
**Status: v0.4.0 is released as a signed, notarised DMG, and the Homebrew tap
builds v0.4.0 from source. That source build is ad-hoc signed, so the app
cannot register the privileged helper: lid-closed mode is armed by the command
route below instead.** See [Building](docs/BUILDING.md).

## Quick start

[**docs/QUICKSTART.md**](docs/QUICKSTART.md) — install it, wire the Claude Code
hooks, and check it is listening. Automatic task detection needs hooks or the
local activity bridge. A timed manual hold is available for other apps.

## What it does

- Under `Auto`, holds `PreventUserIdleSystemSleep` while an agent works: from
  your prompt on, through a tool call that says nothing for hours, and after the
  turn while a build or a subagent it left behind still runs.
- Asks macOS for `NetworkClientActive` alongside it, so a held Mac is not left
  awake with its network clients dropped. **Awake but unreachable is the failure
  this exists to prevent.** It is a request and not a promise: macOS may decline
  it on battery or under thermal pressure.
- **Holds no display assertion by default.** Your screen sleeps normally while
  the work continues. **Screen while the Mac is kept awake** in Settings, under Power,
  keeps the screen on when you want that.
- Under `Auto`, releases as soon as every agent waits for your next message and
  none has [asked for more](docs/QUICKSTART.md#let-an-agent-ask). A permission prompt
  holds for 15 minutes, in case you are close.
- Says first whether the Mac is kept awake, and why. Below that are your sessions:
  which wait on you, which work and for how long, and which are done. A session that
  has been silent for a while and still holds the Mac says why and until when.
- Under `Auto`, every hold has an end: a session
  [a limit on silence](docs/QUICKSTART.md#what-auto-holds-for), and a request the
  time it asked for. An agent that crashed cannot pin the machine awake forever.
- A switch with Off, Auto and On. Off prevents a wake hold. Off and Auto
  survive a restart.
- A 30-minute manual hold for apps without task hooks.
- A battery floor: at or below 15% on battery, it releases its holds and asks
  the installed helper to restore its lid setting, in Off, Auto and On. In
  Auto and On, if nobody has used the Mac for 5 minutes, it then shows a window
  with a 60-second countdown and asks macOS to sleep, even if other apps hold
  wake assertions. A key press or a pointer move cancels it, and
  **Sleep at the floor** in Settings, under Power, turns it off. macOS can refuse the request; the panel reports
  failures.
- When the battery cannot be read for longer than a minute, it releases its holds.
- [A plugin for Claude Code and Codex](docs/QUICKSTART.md#2-connect-your-agents) that
  one command installs, and hook setup for Cursor. ChatGPT, Claude
  desktop, and cmux need a launcher that sends activity events or a manual hold;
  opening an app alone does not show that an agent is working.
- Shows the command for each agent the first time it runs, and asks nothing else.
  Everything has a default that you can change later.
- [Counts the tokens](docs/QUICKSTART.md#count-tokens) that Claude Code and Codex use,
  by day and repository, beside the battery the Mac lost while an agent worked. The
  plugin reports them. What Claude Code asks for itself, such as the title of a session,
  is not in these counts: that was a third of the tokens in one short session we
  measured, and half in another. Cursor does not report its tokens on this Mac.
- Opens at login once you ask it to, and installs nothing until you do.
- Says when a newer version is published. It downloads no update and never
  replaces itself.
- [Lets an agent ask](docs/QUICKSTART.md#let-an-agent-ask) for the Mac to stay
  awake, through an MCP server or the `coffeebar` command: for up to 4 hours at a
  time, with a reason that you see in the panel. You can revoke it, and Off and
  the battery floor always win.
- Tells an agent what it needs to know before heavy work: how much battery is
  left, whether the Mac is already busy, hot or short of memory, and whether
  closing the lid stops the work. The answer carries no session identity, no
  working directory and no message text. It does carry the reasons that agents
  gave for their requests, as they wrote them.
- [Makes room](docs/QUICKSTART.md#optional-make-room-for-the-agents) when memory
  runs low while an agent works: it offers to quit apps that you listed and are not
  using, and to open them again afterwards. Nothing quits without your click, and
  nothing is forced. On battery it can slow the same apps down instead. The list is
  empty until you fill it, and no request to coffee-bar can read it.

It has no Dock icon and no main window. Look for the cup at the right end of the
menu bar. Two windows open by themselves: Settings with the first steps at the first
launch, and the countdown at the battery floor. The gear at the foot of the panel opens
Settings, with six pages: General, Agents, Power, Lid closed, Make room and Tokens.

coffee-bar makes exactly one outbound request. At most once a day when it
starts, and whenever you press Check now, it asks this project's site which
release is current; it carries no identifier and no query string, and there is
no setting that turns it off. Everything else stays on the machine.
[Security](SECURITY.md) prints that request in full.

## Lid-closed mode

Everything above holds the Mac awake with the **lid open**. Closing the lid still
sleeps it, because a power assertion does not survive the lid — overriding it
means changing a system setting, and that needs root.

coffee-bar's everyday work needs no root and no password, and the app never
elevates its own privilege. Lid-closed mode is an opt-in extra, and the only
part of the product that involves root at all. There are two routes into it: the
**Arm lid-closed mode** button on a signed build, and `sudo coffee-bar-probe arm`
everywhere else. A Homebrew install has only the second, and that one asks for
your password because `sudo` does.

- **One button on a signed build.** The notarised DMG carries an
  **Arm lid-closed mode** button in Settings, under Lid closed. coffee-bar
  asks macOS to install a small privileged helper, and **macOS runs that helper,
  not coffee-bar.** The app process never elevates: it takes no credentials and
  runs no interpreter as root. In v0.3.0 and v0.3.1 the button says that it failed
  while the Mac stays awake:
  [what to do with those](docs/QUICKSTART.md#on-an-unsigned-build).
- **Approval is yours, and nothing prompts you for it.** macOS files the helper
  away switched off, and you turn it on under System Settings → General → Login
  Items & Extensions. On this route there is no dialog to accept and **no
  password, at any point.** If you are waiting for something to pop up, nothing
  will: the first click reports that the helper is waiting on you, and you press
  the button again once you have approved it.
- **It is removable from the same page**, and removal ends the hold before it
  unregisters, so the sleep setting is never left changed with nothing to put it
  back.
- **The hold has a length, and it is yours to set.** You choose it on that
  page, the `sudo` command it prints carries the same number, and
  24 hours is the ceiling either way. A root process still holding the setting
  after whatever armed it has gone is the failure that ceiling exists to bound.
- **On an unsigned build the button copies the command.** A Homebrew install is
  unsigned by design: the formula compiles the source on your machine, so the
  bundle carries no team identifier and macOS has nothing to pin a helper to.
  Those builds arm the mode with `sudo coffee-bar-probe arm`, the route it has
  always had. That route is **not deprecated**.

While a hold that you armed with the button is on, the panel and Settings show how
much time is left. **Start again** ends the hold and starts a new one for the time that
is set in Settings.
`coffeebar status` says whether closing the lid puts the Mac to sleep, however the
mode was armed. Off does not end the mode:
**End** beside the time does, or the probe's `revert`. If the lid is shut when the mode
ends, the Mac goes to sleep at once, unless an external display is on and the charger is
connected.
[How lid-closed mode works](https://arangogutierrez.github.io/coffee-bar/docs.html)
has the whole flow, both routes, and the reasoning.

## Documentation

| | |
|---|---|
| [Quick start](docs/QUICKSTART.md) | Install, hooks, first-run check |
| [Building](docs/BUILDING.md) | Toolchain, building from source, the capability probe |
| [Accepted risks](docs/ACCEPTED-RISKS.md) | Behaviour we chose to keep, with the reason and the guard |
| [Roadmap](docs/ROADMAP.md) | Milestones and what each one ships |
| [Security](SECURITY.md) | Reporting, the network and privacy boundaries |

## Licence

Apache-2.0. A copy ships inside the app bundle and lives in [LICENSE](LICENSE).

coffee-bar comes with **no warranty**. It does not save or recover your work,
and it cannot guarantee your Mac stays awake — macOS, another app, or an
administrator policy can sleep the machine whatever coffee-bar asks.
[What to expect](https://arangogutierrez.github.io/coffee-bar/terms.html) says
this in full.

coffee-bar is a personal project by Carlos Eduardo Arango Gutierrez. **It is not
an NVIDIA product.** NVIDIA does not endorse, support, or warrant it.

"Claude Code" is a third-party mark used nominatively; coffee-bar is not
affiliated with or endorsed by its owner.

Found a bug? [Open an issue](https://github.com/ArangoGutierrez/coffee-bar/issues/new).
