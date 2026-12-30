<!--
Copyright 2026 Carlos Eduardo Arango Gutierrez
SPDX-License-Identifier: Apache-2.0
-->

# Security policy

## Report a vulnerability privately

Use GitHub private vulnerability reporting:

**https://github.com/ArangoGutierrez/coffee-bar/security/advisories/new**

That route is enabled and is the one to prefer: it keeps the report private and
attaches it to this repository.

If you cannot use it, email the maintainer directly:

**arangogutierrez@gmail.com** — Carlos Eduardo Arango Gutierrez

coffee-bar is a personal project. It is not an NVIDIA product, and a report sent
to a work address will not reach the maintainer any faster.

Do not open a public issue, a discussion, or a pull request for a security
problem. A public report tells everyone at once, including the people you do not
want to tell.

Include, if you have them: the affected version or commit, the macOS version and
build, the hardware model, the steps to reproduce, and what an attacker gets.
`CONTRIBUTING.md` shows the commands that print the first three.

Expect an acknowledgement within 7 days. There is no bounty programme.

Please give the maintainer 90 days to ship a fix before you disclose publicly.
If the flaw is already exploited in the wild, say so — that shortens the clock.

## Supported versions

| Version | Supported |
|---|---|
| `main` | Yes |
| v0.4.x | Yes |

v0.4.0 is the newest release, and the Homebrew tap installs from its tag. `main` and the
v0.4.x line both get fixes. Earlier lines do not.

`scripts/build-app.sh` derives the version from `git describe --tags`. A build
from a clone reports the last tag plus the commits since it, such as
`0.4.0-3-g1258578`. A release tarball carries no `.git`, so the Homebrew formula
passes the version in through `COFFEE_BAR_VERSION` instead. The `0.0.0-dev`
fallback now appears only when neither source is available. Report the commit as
well as the version.

## What coffee-bar does, and what it deliberately does not

These are the properties a security report should be measured against. Each one
is a commitment, not a description of current luck.

### It reads agent metadata only, never transcript contents

coffee-bar tracks which agent sessions are running and what state each one is
in. It does not read, parse, store, or display the contents of an agent
conversation. `transcript_path` and `~/.claude/projects/**/*.jsonl` hold
proprietary source code and secrets, and coffee-bar stays out of them.

From each hook payload it decodes the name of the event (`hook_event_name`), which
session it is (`session_id`, `conversation_id`), where it runs (`cwd`,
`workspace_roots`), how it started (`source`), whether it gave way to another
session in the same process (`reason`, when it ends), which tool call it is about
(`tool_name`, `tool_use_id`) and which subagent made it (`agent_id`), the kind of a
notification (`notification_type`), and the `type` and `status` of each entry in
`background_tasks`. From the event that follows a request to a model it decodes the
`model`, whether a subagent asked (`agent_id`), the id of the answer (`response_id`, kept in memory to tell a second
report of the same request) and the numbers in `usage` or `token_usage`:
`input_tokens`, `output_tokens`, `cache_read_input_tokens`,
`cache_creation_input_tokens`, `cached_input_tokens` and
`cache_write_input_tokens`.

The `curl` line in the quick start sends the payload and nothing more. The hook
command also sends the number and the start time of the process it ran under, which
is the agent. coffee-bar uses that to notice that an agent was killed, and never to
slow that process down.

Everything else in a payload is dropped where it is decoded: prompts, replies,
command lines, error output, the text of a notification, and the description of a
background task. Tests hold that against recorded payloads which carry all of
them.

It reads one thing about you rather than about an agent: how many seconds ago the
last key press or pointer move was. It asks for as long as it runs, on mains and
on battery, each time it looks at the sessions. The number has two uses.
At the battery floor it decides whether somebody is at the Mac. After a
permission prompt it decides whether somebody can have answered it. It does not
say which key or where, coffee-bar stores and sends none of it, and macOS asks
for no permission because there is nothing in it to protect.

**Token counts come from what an agent reports, and never from a transcript.**
Reading transcripts for them was rejected by design. An agent reports them in the
hook event above, or, if you add the lines for it, Claude Code sends metrics. A
metrics message has no prompt and no reply in it. It does carry who you are: Claude Code
puts your account email, your user ID and your organisation ID beside every
number. coffee-bar keeps what is on a list and drops the rest where it is
decoded. Of the metrics, it reads `claude_code.token.usage`. Of what is
attached to a number, it reads `type`, `model`, `query_source` and
`session.id`. Of a model that is named by a path, it keeps the last part, because
the rest can hold a cloud account or a folder of yours. The session ID is used to
find the repository and is never written. The repository is the name of the
folder the session started in. Your home folder is named after you, so work in it
is counted without a repository, and so is work in `~/.claude/worktrees`.

What it writes is `~/Library/Application Support/coffee-bar/tokens.json`, mode
`0600`: a count per day, tool, model, repository, kind of token and part of the
agent, and the battery that went meanwhile, for 90 days. A file that it cannot
read is not overwritten: it is kept beside the new one as
`tokens-set-aside-<day>.json`, also for 90 days. `tokens.lock` is an empty file
that keeps a second copy of the app from writing. None of them exists before you
set up an agent that reports tokens, and **Count tokens** in Settings, under
**Tokens**, turns the counting off. **Delete all token counts** on the same page
removes every count and every file that was set aside.

This is a privacy commitment and it binds future work.

If you find code that reads transcript content, that is a vulnerability under
this policy. Report it.

### It makes exactly one outbound request, and this section says what it is

No telemetry, no crash reporting, no analytics. **One** outbound request exists
in the shipped code and it is the update check: a `GET` of a static JSON file on
this project's own site, which answers "which version is current" and nothing
else.

**It tells you. It does not update itself.** Nothing is downloaded but that
file, no bundle is replaced, and no installer runs. The whole outcome of a check
is a sentence in Settings, under General, beside the interval, and a line in the panel
when there is a newer version. That is why the Sparkle appcast this
section used to hold on record was narrowed away rather than built: `brew
install coffee-bar` puts the app inside the Homebrew prefix, so an app that
replaced its own bundle would desynchronise Homebrew's manifest and the next
`brew upgrade` would fight it — and an updater framework would be the first
third-party code ever linked into this binary, sitting in the update path, which
is the highest-trust path in the application.

**What the request carries, in full.** coffee-bar adds **no identifier of any
kind**: no install ID, no machine ID, no user name, no host name, no custom
`User-Agent`, no cookie and no body. The address is
`https://arangogutierrez.github.io/coffee-bar/latest.json` with no query string
and no fragment, the method is `GET`, and the session is ephemeral, refuses
cookies, keeps no cache and queues nothing for later.

That leaves the headers macOS puts on every request an application makes, which
coffee-bar does not choose and does not modify. They are listed here rather
than left for you to find with a proxy. Measured on this machine by pointing the
shipped session configuration at a loopback listener and printing what arrived:

```
GET /coffee-bar/latest.json HTTP/1.1
Host: …
Cache-Control: no-cache
Accept: */*
User-Agent: <application>/<version> CFNetwork/3860.600.21 Darwin/25.5.0
Accept-Language: en-US,en;q=0.9
Accept-Encoding: gzip, deflate
Connection: keep-alive
```

Two of those say something about the machine and neither identifies an install.
The `User-Agent` names the application, its version and the OS build; every copy
of the same build on the same OS sends the same string. **`Accept-Language`
carries the language you have set**, which is the only line here that is about
you rather than about the software, and it is stated because "in full" has to
mean in full — the first draft of this section listed the `User-Agent` alone and
was corrected by the measurement above rather than by reading the code.

**Why `Accept-Language` is disclosed rather than removed, so that nobody
"fixes" it by weakening the guard.** Every header in that block is supplied by
the operating system for every `URLSession` request any application makes.
coffee-bar sets none of them, and none is what this policy means by an
identifier: an identifier is something the APP adds that tells one install from
another, which is what the no-identifier promise above rules out.

Removing `Accept-Language` would mean setting a header, and setting a header
needs `URLRequest` — the request-construction API that
`noLinkedTargetCanReachTheNetworkByAddress` **deliberately keeps banned even in
the one file entitled to reach the network**. That ban is exactly what makes
"there is no request object here on which a header could be set" a structural
fact rather than a promise somebody has to keep. Trading that structure away to
drop a locale string would be a bad bargain, and a rule that permits one header
is a rule that has to adjudicate every future one. If you are reading this
because you want to strip the header: the answer is no, and this paragraph is
the reason.

**How often, and how to see it.** At most once a day, and only when coffee-bar
starts. There is no timer: a coffee-bar sitting in the menu bar all week makes
one request, not seven, because the interval is enforced against a stamp in your
preferences rather than by anything this process holds. Settings, under General, says
what the last check concluded, when it ran and how often it does, and has a Check now
button that makes one on demand. The panel has a line only when there is a newer
version. The "no hidden durations" rule in `docs/ROADMAP.md` is why both the
period and the timestamp are on the surface rather than only in this file.

If you find a second outbound request, or an identifier on this one, that is a
vulnerability under this policy. Report it.

**It opens sockets, and none of them is a network socket.** Ingest
listens on a **unix domain socket** at
`~/Library/Application Support/coffee-bar/ingest.sock`, mode `0600`, so hooks and
the local activity bridge can post session events. A second one beside it,
`metrics.sock`, takes the token counts of Claude Code. It exists only once your
own Claude Code settings send them there. A unix domain socket lives in the
filesystem namespace: it has no address, no port and no route off this machine,
and the file permissions are what stop another user reaching it.

Both unix sockets follow the same rules.
`PrivateSocket` holds an exclusive local file lock for the listener lifetime.
It records the socket identity in that locked file and calls `Darwin.connect`
**against that same local path** before recovery. A full accept queue can also
return `ECONNREFUSED`, so that error alone does not prove that an owner is dead.
Recovery requires the lock. If the lock file names the refusing socket, coffee-bar
replaces it. If not, as with the socket that v0.3.1 leaves behind, coffee-bar asks
the kernel whether any process of this user has that socket open, and replaces it
only when none does. A socket that a process holds, or a symlink that leads to
any socket, is preserved and start is refused. The same applies when the process
list cannot be read. A symlink that leads nowhere is removed, and only the link.

Five facts back the network claim, all checkable from a clone:

- **One file reaches the network, and it is named.** `UpdateChecker.swift` is
  the only file in `Sources/` allowed to name `URLSession`, and it names none of
  the other address-shaped APIs. The guard that holds this is
  `noLinkedTargetCanReachTheNetworkByAddress` in
  `Tests/CoffeeBarUITests/AppLayerBoundary_test.swift`: it bans `URLSession`,
  `URLRequest`, `NSURL`, `CFNetwork`, `getaddrinfo`, `gethostbyname`,
  `NWConnection(host:`, `NWConnection(to:`, `NWConnectionGroup`, `.hostPort(`,
  `NWEndpoint.hostPort`, `AF_INET`, `sockaddr_in`, `inet_pton` and `inet_addr`
  across every target the `coffee-bar` binary links, and relieves that one file
  of `URLSession` alone. `URLRequest` staying banned
  there is what leaves no request object on which a header could be set, which
  is the structural half of the no-identifier promise above.
- **One host, pinned.** `theOnlyEntitledFileReachesOnlyThePinnedHost` reads
  every `https://` address out of that same set of files and refuses one naming
  anywhere but `arangogutierrez.github.io`, and
  `theOneFileThatReachesTheNetworkSendsNoIdentifier` reads the entitled file for
  the vocabulary of identity. Grep for the guards by name rather than for a line
  number: this section used to cite one, and the next edit above it made the
  citation point at unrelated code.
- **What listens is bound to the filesystem, not to a port.**
  `PrivateSocket.swift` imports `Network` and builds an `NWListener`, after it sets
  `parameters.requiredLocalEndpoint = .unix(path: path)`, so it answers on a unix
  socket and never on an IP endpoint. No other file builds a listener.
- **What connects is bound to the filesystem too.** `connect(` is called twice
  in `Sources/`, in `PrivateSocket.swift` and in the `coffeebar` command, both
  on `sockaddr_un`: a filesystem path, never an IP address or a host name.
- `Package.swift` declares no external package dependencies, so no third-party
  code is fetched or linked, and none of it can open a socket on coffee-bar's
  behalf. That is unchanged by the update check, which is why it was built out
  of `Foundation` rather than out of an updater framework.

This section previously read "opens no socket … `connect(` returns zero hits".
That became false when ingest landed, and a security policy that fails its own
grep is worse than no policy. It then read "makes no network egress … no update
ping", and that became false when the update check landed. Both are recorded
rather than quietly overwritten, because this file promised that the day an
outbound request existed it would say so explicitly.

Any FURTHER outbound request is opt-in, off by default, and named here before
the release that carries it. This paragraph grants no permission to add
telemetry, and the update check is not a precedent for one: it sends nothing
about you, which is the whole reason it was allowed.

`TelemetryRecon` is the one component whose name suggests otherwise. It reads
three local files — the Claude Code managed settings, the user settings, and the
Codex config — and looks for an OTLP endpoint that is already configured. It
inspects files. It never contacts the endpoint it finds.

`TapWiringReader` tells whether Claude Code sends its token counts to
coffee-bar, and whether an organisation has decided about telemetry. It reads
`~/.claude/settings.json`, `~/.claude/remote-settings.json`,
`managed-settings.json` and `managed-settings.d` in
`/Library/Application Support/ClaudeCode`, and the
`com.anthropic.claudecode.plist` profiles in `/Library/Managed Preferences`. It
keeps the names of telemetry settings and never a value, and it writes none of
these files.

### It does not influence agent behaviour

coffee-bar observes. It never returns a decision, a permission decision, or a
stop signal to an agent tool, and it never answers a prompt for you. A power
utility that can block your tool calls is a supply-chain risk, so it does not
have that power.

**Three channels cross the ingest socket: one for hooks, one to read and one to
ask.** Until v0.3 there was only the first, and the promise above held by construction:
the listener had a single response builder, it hard-coded a zero-length body,
and coffee-bar had no way to say anything to anyone. A read route replaces that
construction with a rule, so the rule is written down here.

**The hook channel stays mute.** Your agent tool runs the hook; you did not ask
for its output and you never see it. Claude Code executes hooks and can act on
what they print, and the `curl` in the documented hook command writes a response
body to its stdout — so a body on that reply would be coffee-bar talking into
your agent behind your back. Every answer `POST /event` gives carries a
zero-length body, on every code path: the served one, a payload that will not
decode, a request the framer cannot frame, a request over the size cap, and a
connection refused over the connection cap before its request line is even read.
That is measured on the wire rather than argued from the source, by
`everyAnswerTheEventPathGivesCarriesNoBody` and
`aConnectionRefusedOverTheCapAlsoCarriesNoBody` in
`Tests/CoffeeBarIngestTests/IngestListener_test.swift`.

**The read channel answers only when asked.** `GET /status` on the same socket
returns coffee-bar's own state as JSON: a schema version, the version string the
panel shows, the control position you chose and the one that applies when On
ends, whether an assertion is held right now and why, how many sessions are
working, how many wait on you, how many are done, the last two in one number as
before 0.4.0, the power source, the charge and the
battery floor, how short macOS says memory is, how busy the processors are and how
hot the Mac is, whether closing the lid would put it to sleep, whether sleep is
switched off for the whole Mac, the requests to stay
awake with the time each has left, one word for the hook health of each tool, and whether
this process is answering on the socket, whether a new request would be
refused, and how many apps the panel offers you to quit, as a number without
names. An agent can poll it to find out what coffee-bar is doing. Nothing on the
socket reaches an agent that did not go and read it.

The command is

```
curl --fail-with-body --unix-socket ~/Library/Application\ Support/coffee-bar/ingest.sock \
     -H 'Content-Length: 0' http://localhost/status
```

and the `Content-Length` header is required rather than polite: one framer
serves every channel and it declines any request that declares no length, so a
read is refused on the same terms a malformed post is.

**The control channel lets an agent ask for one thing: time awake.**
`POST /hold` asks coffee-bar to keep the Mac awake, and `POST /release` ends such
a request. Until v0.4.0 nothing could be changed through the socket. This is what
bounds it now:

- **A request says who asks, what for and for how long**, from 60 seconds to 4
  hours. The panel shows each one with its reason and a **Revoke** button. There
  can be 16 at once.
- **Off is absolute, and so is the battery floor.** Each refuses new requests and
  ends the ones there are. No request can change the position of the switch, the
  floor or any other setting, start the lid hold, or put the Mac to sleep.
- **Revoke** ends one request and refuses every new one for an hour, whatever name
  it comes under. **Allow** in the panel ends that early.
- **What an agent writes is text and stays text.** The holder and the reason are cut
  to one printable line of 64 and 140 characters. They are kept in memory, shown
  in the panel and in `/status`, and written to no file and no log. An agent can
  put anything there, so read a reason as a claim and not as a fact.
- **One effect beside sleep.** A request counts as an agent at work. If you turned
  **Quiet everything else** on, the apps you listed are slowed down on battery while
  the request lasts, as they are while an agent works. When memory is low, the panel
  offers you to quit them. No request can add an app, see the list or click. The app
  that a request names, what it started and what started it are left out of both.
- A request can name a process, and then it ends when that process does. The one
  that asks is known too when it is an MCP server, and ends a request that names no
  other. coffee-bar looks up when that process started, and what belongs to it, for the
  exception above. It does nothing else with it.

**The MCP server puts text in front of a model, once you add it.** `coffeebar mcp`
runs only when an agent tool starts it, and it does so because you put its line into
that tool's settings or installed the plugin below. It offers three tools over the two channels above. With them it
hands the tool a paragraph that says what coffee-bar is for, when to call each tool,
and that a refusal is to be accepted. Your agent tool may show that paragraph to the
model in every session. It is `MCPTool.instructions` in
`Sources/CoffeeBarClient/MCPTools.swift`, the same for everybody, and it carries
nothing about you or this Mac. What other programs wrote about their requests is
quoted and named as theirs in the answer of `power_status`. That makes it harder and
not impossible for one agent to mislead another through a reason.

**The plugin is text, one short script and one short module.** You install it with a
command of Claude Code or Codex. Settings shows you that command, and coffee-bar
never runs it. The plugin's hooks and its MCP server run `plugin/scripts/coffeebar`, which looks for the
app in four fixed folders and becomes the `coffeebar` command in it. `/Applications`
comes first and the `Applications` folder in your home last, because any program you run
may write to that one. The script downloads nothing, and without the app it does nothing.

The module, `plugin/hooks/register.js`, is for Claude Code alone, which loads it into
itself and does not put it in a sandbox. After each request to the model it passes on
the name of the model, four counts, the session, its folder, and the id of the subagent
that asked, if one did. Of that id coffee-bar keeps only that there was one. The answer of
the model is within the reach of the module, and it does not read it. It has fewer than 40
lines and starts nothing but the script. A test compares the whole file with its text, so
no change to it goes in unseen, and others run it.
Codex loads no module. It runs none of the plugin's hooks until you have trusted them.

**The commands follow the default branch of this repository.** They name no version, so
the plugin manager of Claude Code or Codex takes what is on `main` when you install, and
again when you update. Whoever can write to `main` can therefore change what runs on your
Mac, the module included. [The quick start](docs/QUICKSTART.md#2-connect-your-agents) says
how to name a tag instead.

The plugin also brings a skill, `plugin/skills/keep-awake/SKILL.md`. Your agent tool shows
the model its description in every session and the rest when the model asks for it. It
says when to call the three tools, what to do when memory or battery is short, and not
to keep the Mac awake in another way. It is the same for everybody. The plugin asks for
no permission: your agent tool still asks you before a tool runs, unless you have told
it otherwise. coffee-bar learns whether the plugin is there, and on or off, from the key
`enabledPlugins` in `~/.claude/settings.json`. For Codex it looks only whether the folder
`~/.codex/plugins/cache/coffee-bar/coffee-bar` exists, which says nothing about on or off.

Four commitments bound the channels to read and to ask, and each one is a property of
the code rather than of how it is currently called:

- **The read route changes nothing.** Every verb but `GET` draws a refusal there,
  and the refusal happens before the state is read. The two control routes take
  `POST` and nothing else.
- **The status publishes counts, never sessions.** The payload type has no field for
  a session identity, a working directory, a transcript path or any message text,
  and hook health crosses it as a single word per tool rather than as the list of
  events you have left unwired. The one free text in it is the id, the holder and
  the reason of each request: whoever reads the status sees what the program that
  asked chose to write there.
  `theReadPayloadCarriesASchemaVersionAndNothingUnlisted` pins the whole key set,
  so a field added later has to be read against the transcript commitment above
  before it can ship.
- **They add no access control, and that is deliberate.** There is no token and
  no port. The socket is mode `0600` inside a mode `0700` directory, and the
  filesystem is the boundary, the same boundary the hook channel has always had. A
  token would be a second mechanism to leak, and it would not narrow who can
  already reach the socket: as §4.1 of the design says, any process running as you
  can post to it, and any process running as you can read from it. Such a process
  can also run `caffeinate` and keep the Mac awake without a trace in the panel.
- **They open nothing new.** Same socket, same bind. The commitment above is
  untouched: these channels are the unix socket, and the one outbound request
  named there is the update check and nothing else.

If a future release lets an agent change anything else through this socket, that
is a new commitment and it is written here first.

### It touches other apps only from your list, and quits none without a click

In Settings, under **Make room**, you can list apps that may do so for an agent. The
list is empty until you add one, and nothing that comes through a socket can read or
change it. It is a preference of the app, so any program that runs as you can. This is what coffee-bar does with it, and its limits:

- **It asks an app to quit when you click a line that names it**, the way the app's own
  Quit command does. The app can refuse. There is no force: the code has no call for it
  and sends no signal, and a test holds that.
- **With Quiet everything else on, it slows listed apps down on battery** while an agent
  works. That is a priority that macOS lets every program set on processes of the same
  user. It ends with the work, and a list on the disk undoes it after a crash.
- **To do this it reads what runs.** Of each app: its identifier, its name, its process
  number, where it is, whether it is in the Dock and which one is in front. Of each
  process: its number, the process that started it and the path of its program, to find
  what belongs to an app and what is an agent. While something is slowed down, also the
  name, the owner and the group of every process and whether it is slow already. Of each
  one that is slow, no matter who did that: when it started, and the number that macOS
  gives to everything one app started. And which processes keep the Mac or the screen
  awake.
  It never reads the arguments of a process, its windows or its memory. macOS asks you
  for no permission, because each of these is open to every program that runs as you.
- **What it writes is short.** The identifiers on your list, in the preferences of the
  app. Of each app that it asked to quit for you: the identifier, the name, the time,
  where the app is and its process numbers, in
  `~/Library/Application Support/coffee-bar/state/quit-apps.json`, mode `0600`, until the
  app runs again, you keep it open or you choose **Leave closed**. Of each process that
  it slowed down: the number, the name, when it started, when it was slowed down, how it
  was before, the number of what its app started and the identifier of this start of the
  Mac, in `demotion-journal.json` beside it, until that is undone. None of it leaves the
  Mac.

Without an app on the list, coffee-bar follows none of this: a test holds that it does
not even remember which app was in front. The menu from which you add an app shows what
is open, so coffee-bar reads that while the page **Make room** is there.

### It never elevates its own privilege

v0.1 holds `PreventUserIdleSystemSleep`, an unprivileged
`IOPMAssertionCreateWithName` call that any user process may make. v0.1 needed
no root at all: no privileged helper, no `LaunchDaemon`, no `sudo` prompt, and
no kernel extension.

**Three of those four promises change in v0.2, and they are restated here rather
than quietly dropped.** Lid-closed mode installs a `LaunchDaemon` —
`com.coffeebar.probewatchdog` — and it needs `sudo`. The kernel-extension
promise does not change: coffee-bar ships no kernel extension and will not.

The one that matters most is the one that does not change either. **coffee-bar
never elevates its own privilege.** The app process never becomes root, in any
version, and it never asks you for a password. It cannot elevate itself, and it
cannot ask you to elevate it. What it can do, since v0.3, is ask *macOS* to
install and run a separate job as root on your behalf, through `SMAppService`;
macOS runs that job only after you have enabled it by hand, and the sections
below set out what it may do and how each end authenticates the other.

**The root path is still opt-in, and you are still the one who takes it.** In
v0.2 that meant one thing: you type `sudo coffee-bar-probe arm` in your own
shell. It now means one of two, depending on how your copy is signed, and
neither of them happens without you.

**Two sentences that were true in v0.2 change in v0.3, and they are restated
here rather than quietly dropped.** They read: "The app shows no authorization
prompt, installs no privileged helper of its own, and has no route to becoming
root." and "It cannot arm lid-closed mode, cannot install that daemon, and
cannot revert one." On a Developer ID signed build the middle clause of the
first is now false, and the whole of the second is: the app asks macOS to
install `com.coffeebar.probehelper`, arming lid-closed mode is a button rather
than a command you type, and taking the helper back off reverts the hold before
it unregisters the job.

**What did not change is the part that carries the security.** There is still no
authorization prompt, and still no password, ever. A registration gets no modal:
macOS refuses the first attempt outright and files the request under
coffee-bar's name in System Settings › General › Login Items & Extensions, where
*you* have to find the switch and turn it on. Until you do, nothing of
coffee-bar's runs as root. When macOS lists the helper and does not start it, a click
on **Arm lid-closed mode** takes it off and registers it again, once, and never while
sleep is turned off. Your switch decides about that registration too. The menu bar app itself still holds only the
unprivileged assertion, on every build: changing `SleepDisabled` is the root
job's doing, and the two are separate processes. The app still has no route to
becoming root itself — `AuthorizationExecuteWithPrivileges` and `NSAppleScript
"with administrator privileges"` would each take your password inside
coffee-bar's own process, and `theAppLayerNeverReachesForPrivilegeEscalation`
refuses them, and eight more names, for every file in the app layer. What
changed is who collects the consent, not whether it is required.

**The `sudo` route is not deprecated, and for many installs it is the only one.**
A build that carries no team identifier registers nothing and is never offered
the button — that is every Homebrew install, which compiles on your own machine
by design, and anything built by `scripts/build-app.sh`. There the app prints
the command for you to run — the same posture it already takes with hook
configuration, where it prints the snippet and refuses to write
`~/.claude/settings.json` for you.

**Open at login writes one file outside its own folder**, as you and for
you alone: `~/Library/LaunchAgents/com.coffeebar.loginitem.plist`. It holds the path of
the app. Turning the switch off removes it. Deleting the app does not.

You can see exactly what it holds, at any time, with:

```
pmset -g assertions
```

The app's assertions are named `coffee-bar is serving` and `coffee-bar is
keeping the network up`, plus `coffee-bar is keeping the display awake` when you
have opted in to the display hold. The capability probe's is named
`coffee-bar probe baseline`. The names are deliberately distinct so a stranded
assertion can be attributed to the code that stranded it.

### What the privileged path may do, now that M5 has shipped

M5 adds a root path so the Mac can stay awake with the lid closed. It ships as a
**root CLI plus a launchd watchdog**: you run `sudo coffee-bar-probe arm`, and
that installs the daemon `com.coffeebar.probewatchdog`, which supervises the
setting and puts it back. This policy is the authoritative bound on that path,
and a shipped binary that exceeds any clause below is a vulnerability under this
policy:

- **There is a Mach service now, and every peer on it is pinned (#71).** This
  section used to say there was none, and that was true of M5. What replaced it
  is not a weaker version of the same promise: the endpoint
  `com.coffeebar.probehelper` accepts a connection only from code that satisfies
  `anchor apple generic`, the Developer ID marker OIDs, team `85FN4Z37V8` **and**
  bundle identifier `com.coffeebar.app`. The app accepts an answer only from a
  helper that satisfies the first three and has the identifier
  `com.coffeebar.probehelper`. That is a check of the answer: by then the request,
  which is a length of time or "end it", has been delivered. The next section is
  the whole of that argument. **The CLI path is unchanged and still ships**; a bundle that is not
  signed by that team registers nothing and is not offered the button.
- Its verbs are a fixed list, and **none of them takes an arbitrary string**.
  There is no "run this command" and no user-supplied path to execute.
  The complete verb list is `run`, `arm`, `report`, `revert`, `watchdog` and `serve`.
  The one argument that crosses the XPC channel is a TTL in seconds,
  and the helper clamps it on its own side against `JournalRecord.maxTTLSeconds`
  — a peer that passed the code-signing pin is still not trusted to bound a root
  hold, because "signed by the right team" and "not currently compromised" are
  different claims.
- The program the daemon executes is resolved inside the installer and is never
  taken from an argument. Accepting one turned `sudo coffee-bar-probe arm` into
  a one-line root persistence primitive, measured, and the shipped interface
  cannot express it at all.
- Every state-mutating verb takes a TTL. `ProbeVerb.defaultTTLSeconds` gives 8
  hours when you name none, and `JournalRecord.maxTTLSeconds` caps it at 24
  hours however much you ask for. A root process still holding a setting after
  whatever armed it has gone is the failure the watchdog exists to prevent.
- **That cap is counted in elapsed time, not on the clock you can set.** The
  journal records a monotonic since-boot stamp beside its wall-clock one, and
  `WatchdogDecision.decide` measures the TTL against the first of the two. Both
  ends of that subtraction come from `mach_continuous_time`, which nothing in
  userspace can move and which keeps counting while a lidded machine naps. So
  putting the system clock back while a hold is live buys no extra hold: the
  daemon reports the step as a clock anomaly and ends the hold there. Until this
  shipped, a backward step landing inside a live window was invisible to every
  check the daemon made, and it extended the hold by its own size — far past the
  bound stated above, and without limit for a large enough step (#77).
- A reboot resets the monotonic clock. The watchdog compares the journal's
  boot-session UUID with `kern.bootsessionuuid` to detect a hold from another
  boot. A wall-clock change cannot alter that identity check. Arming refuses
  an unreadable identity before changing power. If the watchdog cannot read
  its own identity later, it restores the recorded setting and clears the
  journal. An older journal with an unsupported schema is refused.
- Supervision is **TTL-only**. There is no heartbeat channel, because there is
  no channel at all. Nothing cuts a hold short when the work finishes early, so
  the hold you ask for is what a machine you have walked away from will spend —
  8 hours if you named no `--ttl`.
- The daemon uses the built-in battery floor of 15% and **does not read your
  `batteryFloorPercent` setting**. A root process reading an unprivileged user's
  preferences is a new data flow into a privileged process, and it deserves its
  own review before it exists rather than after.
- **What ends a hold, stated rather than implied (#74).** On battery it is the
  floor above. That check is guarded by `inputs.onBattery` and sits at rung 5 of
  `WatchdogDecision.decide`, one rung ABOVE the TTL, so it ends a hold whatever
  the TTL says — the hazardous case, a closed machine in a bag, normally runs on
  battery and is bounded by charge rather than by time. **A charge that nobody can
  read for longer than a minute ends the hold too.** When the capacity keys are missing or report a
  maximum of zero, `SystemPowerReader` yields a nil percentage, and a floor
  cannot be enforced against that. The rung above the floor reverts instead, and
  `unknownBatteryEndsTheHold` pins it. The minute is `SteadyPowerReader`'s: one lost reading
  counts as the last good one. Until 0.4.0 that input kept holding, which
  left the TTL as the only bound on a machine whose battery reporting was broken.
  On AC it is the TTL,
  and nothing else in the ordinary course; a thermal abort and a reboot remain.
  This section used to say the model was *scheduled* to change, toward a hold
  that continued indefinitely on AC. It does not do that. An unbounded hold on
  a privileged process is a bound this document could not state, so the hold
  stays bounded and the bound became yours to choose: Settings, under Lid closed,
  offers lengths up to `JournalRecord.maxTTLSeconds`, which is 24 hours.
- **At the end of a hold this process may ask macOS to sleep, and that is all it does
  beside the setting.** Once it has switched sleep on again, and only if the lid is
  shut and macOS would sleep the Mac if it closed now, it calls `IOPMSleepSystem`
  once. macOS looks at the lid only when it closes, so without this a closed Mac that
  another app keeps awake runs on until its battery is empty. The app makes the same
  call without root. No verb, message or argument asks for sleep itself: whoever may
  send `revert` can send a closed Mac to sleep by ending its hold, and in no other way.
  Nothing is asked when a record that can be trusted says that sleep was switched off
  before the hold, while macOS refuses the restore, when somebody else had switched
  sleep on already, and when an `arm` that failed put sleep back itself. `whateverEndsAHoldSendsAClosedMacToSleep` pins the
  request and `anEndThatDoesNotAllowSleepAgainAsksForNone` its limit.
- **On the command route, the length you choose never reaches this process.** With
  the button it does, over the XPC channel and clamped there, as said above. Without
  a signed build, coffee-bar renders it
  into the `--ttl` of the command it prints and you run that command yourself,
  so the value arrives as an argument you typed rather than as a preferences
  file a root daemon went looking for. That is the same refusal the bullet above
  makes for `batteryFloorPercent`, and the reason it costs nothing here is that
  arming is already a thing you do by hand.
- **The heartbeat rung cannot fire on the daemon path, by construction.**
  `decide()` reverts with `.heartbeatLost` when it is handed no heartbeat, which
  is right when a channel exists and has gone quiet. There is no channel here,
  so `LidClosedSession` substitutes the current time — and that substitution can
  only ever make the rung PASS, which means it never ends a hold on this path.
  It is kept rather than deleted because `decide()` is not daemon-only and
  because the TTL is tested BEFORE it: no heartbeat, absent, substituted or
  forged, buys a second past the TTL. Raising the ceiling to 24 hours does not
  weaken that ordering — it is the same ladder, one rung longer.
  `aForgedFutureHeartbeatCannotOutliveTheTTL` pins the ordering and
  `anACHoldRunsTheWholeConfiguredCapAndOnlyTheCapEndsIt` pins that the rung
  stays inert across the whole of that ceiling with no heartbeat anywhere.
- **A thermal or battery abort restores the setting you had, not a safe one.**
  The revert writes the journal's recorded `priorValue`, which is deliberate:
  the daemon undoes what it did and never overrides a choice it did not make.
  The consequence is worth stating plainly, because §8.1 calls thermal pressure
  the real risk. If you had already set `SleepDisabled` yourself before arming,
  the abort hands that value back and the machine still refuses to sleep. The
  abort ends coffee-bar's hold; it is not a thermal safety cutout for the
  machine, and it is the one case where aborting does not reduce the risk.
  Clear your own `SleepDisabled` if you want the machine to sleep on heat.

#### The XPC helper, and exactly what pins it

This section has said three different things, and the sequence is the record of
a decision rather than an embarrassment. It first required a pinned helper,
before anything was built. It then said no helper could exist, because the only
bundle shipping was ad-hoc signed and there was no certificate to pin. It now
says a helper exists and what authenticates it. **The rule never moved.** What
moved was whether it could be satisfied.

**The premise that unblocked it.** The bundle that ships is Developer ID signed
and notarised, so it carries both a team identifier and a full certificate
chain. Measured 2026-08-10 against the installed v0.2.0 bundle:

```
$ codesign -dvvv /Applications/CoffeeBar.app
Authority=Developer ID Application: Carlos Eduardo Arango Gutierrez (85FN4Z37V8)
Authority=Developer ID Certification Authority
Authority=Apple Root CA
TeamIdentifier=85FN4Z37V8
$ codesign -v -R='anchor apple generic' <that app>   ->  rc=0  PASSES
```

**The requirement both ends apply**, `PrivilegedHelperIdentity`, is:

```
anchor apple generic
  and identifier "<the peer's bundle ID>"
  and certificate 1[field.1.2.840.113635.100.6.2.6]
  and certificate leaf[field.1.2.840.113635.100.6.1.13]
  and certificate leaf[subject.OU] = "85FN4Z37V8"
```

The helper demands it of `com.coffeebar.app`; the app demands it of
`com.coffeebar.probehelper`. **Dropping any clause is a different attack, and
none of them is decoration:**

- Without `anchor apple generic` the other clauses are worthless. `identifier`
  and `subject.OU` are both fields the SIGNER chooses, so a local attacker
  self-signs a binary claiming this bundle ID and this team and walks in.
  Measured 2026-08-16 on an ad-hoc fixture, `codesign -v -R='identifier
  "com.coffeebar.app"'` returns **rc=0**; adding the team clause takes the same
  fixture to **rc=3**.
- The two marker OIDs rule out the other chains that also reach an Apple root —
  a development certificate, or a Mac App Store leaf.
- Without `identifier`, any binary this team ever signs is accepted. A team is
  an author, not a program.

**Where the pin may be applied.** In exactly one file.
`PrivilegedHelperPeerGate.swift` is the only place in this package that may name
`NSXPCListener`, `NSXPCConnection`, `setCodeSigningRequirement` or
`machServiceName`, and `PrivilegedHelperClient.swift` is the only place that may
name `SMAppService`. No file anywhere may name `SMJobBless`: it is the
deprecated path, and nothing here needs it.
`noTargetOnThePrivilegedPathReachesForXPCOrSMAppService` enforces the ban and
the two exemptions; `theEntitledChannelFilePinsEveryPeerItOpens` refuses a
connection that is created without a pin and refuses a requirement spelled out
inline, which is the shape somebody reaches for when the real one will not
compile and which reads exactly like a pin. Both connections are pinned
**before** they are resumed: a resumed connection dispatches messages that have
already arrived, so pinning afterwards closes a door the caller is through.
`PrivilegedHelperIdentity_test.swift` evaluates the requirement through
Security.framework rather than reading it, with `/bin/ls` as a positive control
for the harness and as the discriminating negative — a validly signed program
belonging to somebody else.

**coffee-bar still elevates nothing on its own initiative, and this is the part
worth reading slowly.** `SMAppService.register()` does not take a password, does
not run an interpreter as root, and does not install anything itself: it asks
macOS, which lists the request under the app's name in System Settings › General
› Login Items & Extensions and runs the job only once the user enables it there.
`AuthorizationExecuteWithPrivileges` (deprecated since 10.7) and
`NSAppleScript "with administrator privileges"` were both rejected for the
opposite property — each takes the user's credentials inside coffee-bar's own
process — and both remain in the app layer's denylist.
`theAppLayerNeverReachesForPrivilegeEscalation` still refuses `setuid`,
`launchctl`, `AuthorizationRef` and seven more names for every file including the
entitled one. What changed is who collects the consent, not whether it is
required.

**Both paths ship, and the CLI is not deprecated.** `sudo coffee-bar-probe arm`
installs `com.coffeebar.probewatchdog` into `/Library/LaunchDaemons` exactly as
before, and a user who armed it is unaffected by any of this. The registered
helper is a separate job with a separate label — sharing one would let a
registration boot out a watchdog supervising a live hold, leaving nothing to put
`SleepDisabled` back. **A Homebrew install cannot use the helper at all**: that
bundle is built with no `SIGN_IDENTITY`, names no team, and the app reads its own
signature and does not offer the button. For those users the command is not a
fallback, it is the feature.

**What was observed, and when.** On 2026-08-17 a signed Developer ID build of
this branch, team `85FN4Z37V8`, registered the helper, had it enabled in System
Settings, and completed a live XPC round trip: each side set the other's
requirement identifier on the connection, both connections activated, and
`SleepDisabled` moved 0 → 1 with the helper still running afterwards. That
records one run, on one Mac, on one date. It is not a promise about the build in
front of you, and no test in this repository re-runs it — the run needed a
signed bundle, which is opt-in, and a registration approved by hand in System
Settings, so the suite cannot reproduce it.

**Removal and the unsigned fallback were exercised on 2026-08-19**, on the same
Mac and under the same limits as the run above. Removal was sampled at 5 Hz
across the click: `SleepDisabled` returned to 0 while the helper process was
still running, and the helper was gone one sample later. No sample showed the
hold still set with the helper already gone, which is the failure that ordering
exists to prevent. macOS kept the app's entry in Login Items and Extensions
afterwards, because the helper's plist ships inside the bundle, so removal
retires the registration rather than erasing the record of it.

The unsigned fallback was exercised the same day. A bundle presenting
`TeamIdentifier=not set` offered no arming control at all and named the `sudo`
route instead.

Both are one run, on one Mac, on one date, and no test in this repository
re-runs either: one needs a signed bundle and a registration approved by hand,
the other needs an unsigned one. What has been measured about the requirement
itself is that it parses, that it rejects a correctly signed program from
another team, and that the build stamps the helper with the identifier it pins.

The privileged side reads a journal file to know what to restore. That file is
an instruction to a root process, and it is treated as one. All four of these
hold in the shipped code, and they are recorded in `docs/ROADMAP.md` under
"M5 security precondition":

1. Before it reads a single byte, the reader verifies the journal's whole path,
   not only the final file. **Two different bars apply**, and
   `GuardedJournalReader` enforces both:
   - **Every ancestor** is owned by root and is neither group-writable nor
     other-writable. An ancestor may be `0755`, and that is deliberate rather
     than lax: `/`, `/Library` and `/Library/Application Support` are all
     root-owned `0755` in production, so an owner-only rule applied to ancestors
     would refuse every journal on every Mac.
   - **The journal's own directory is exactly `0700`**, and nothing looser
     passes. The journal file is exactly `0600`, and nothing looser passes. A
     `0755` directory is refused; so is a `0640` file, which is unwritable by
     anyone else and still leaks the `armedBy` provenance to every account on
     the machine.
2. The helper refuses a journal whose ownership or mode does not match
   expectation. With a safe transaction lock, it quarantines the journal and
   restores the safe value described below. If the directory or lock is unsafe,
   it also restores normal sleep, which needs no lock. It then leaves the journal
   where it is, and refuses to arm again until the path is repaired. A journal
   that disappears under a hold ends that hold: the watchdog remembers what it
   read last, and restores sleep when the file is gone and the setting is not.
   That memory only ever turns sleep on. Where sleep was turned off already before
   the hold, it does nothing while the path is still safe.
3. The privileged side creates the directory and the file with explicit modes
   (`0700` and `0600`). Neither is left to whichever process created the path
   first.
4. The `armedBy` provenance in the journal — pid, binary path, uid — is advisory
   forensics, never authentication. In this threat model it is
   attacker-controlled data.

`FileJournalStore` creates every directory level it makes with mode 0700 and the
journal with mode 0600. The atomic replace behind each save carries the new
file's mode rather than the destination's, so a journal an earlier build left
0644 is repaired by the next write instead of keeping that mode forever.
`Tests/CoffeeBarPowerTests/JournalStore_test.swift` asserts all of this with
`stat(2)`, after the create path and after the replace path.

One gap stays open on purpose, and the reader is what closes it. The store pins
the mode of a directory it *creates*; it does not chmod a directory that already
exists. An unprivileged process that repairs a path another user may control is
not a fix, and item 1 puts that check on the reader instead. So a journal
directory an earlier build left 0755 keeps that mode — and `GuardedJournalReader`
refuses it rather than assume the writer corrected it.

**This document used to contradict itself here, and the shipped code follows the
stricter reading.** Item 1 asked only that every component be root-owned and not
group- or other-writable, which a `0755` directory satisfies, while this
paragraph demanded that the helper refuse exactly that. Item 1 now states the
rule the code enforces, so the two agree. If item 1 or item 3 is not true of the
code you are reading, that is a vulnerability. Report it.

#### What refusing a journal costs you

A journal that fails these checks is refused. If the path permits a safe
transaction lock, the privileged side **discards the
journal's `priorValue`** — untrusted data cannot be allowed to name the value a
root process restores — and forces `SleepDisabled` to `false` instead.

**If you had genuinely set `disablesleep` yourself, you lose that setting.**
That is the deliberate direction. Refusing to trust the file cannot mean leaving
the machine awake for ever, which is the exact failure the watchdog exists to
prevent, and an untrusted file cannot tell us which of the two you wanted. Until
now this cost was recorded only in code comments and in a line on standard error
that launchd captures, which is not somewhere a user looks.

The refused journal is quarantined rather than deleted. It still proves
something was armed, and it is the only evidence of why a machine stopped
sleeping, so it is renamed and left for you to find.

**The restore comes first.** If macOS refuses to change `SleepDisabled`, the
journal stays where it is and the watchdog stays loaded, and it tries again on
its next check. The same holds for an arm that fails half way: the journal and
the watchdog go only once sleep is what it was before, and until then the command
and the window both say that sleep is still disabled.

If the directory or transaction lock is unsafe, recovery cannot run under the
same lock as arming. The helper then turns sleep on again without the lock,
because nothing can arm over the same path. It leaves the journal where it is,
says so once, and reports the fault until somebody repairs the path. It does this
only for a hold: with no journal, and none that it had read before, a
`disablesleep` over an unsafe path is yours and stays. A secure `0755` journal
directory permits locked refusal recovery; a writable `0777` directory does not.

Whatever the helper can do, coffee-bar releases its own wake assertions at the
battery floor. In Auto and On, if nobody has used the Mac for 5 minutes, it also
gives a 60-second warning and then asks macOS to sleep, and macOS can refuse that
request.

A sound journal over a Mac whose `SleepDisabled` is off again keeps nothing, and
the next `arm` replaces it. That is the state after
`sudo pmset -a disablesleep 0`. A file that fails the checks is never replaced
this way.

## Things that are not vulnerabilities

- **A Homebrew-installed bundle is ad-hoc signed, not Developer ID signed.** The
  formula builds from source on your own machine, so the result carries no team
  identifier:

  ```
  codesign -dv /opt/homebrew/opt/coffee-bar/CoffeeBar.app
  Signature=adhoc
  TeamIdentifier=not set
  ```

  That is the tap's design, not a defect. Homebrew compiled the code locally, so
  the bundle never crossed a trust boundary and carries no quarantine flag.
- **A bundle built by `scripts/build-app.sh` is unsigned.** Same reason.
  Gatekeeper quarantines such a copy handed to another Mac.
- **The version carries a commit suffix, such as `0.1.0-3-g1258578`.** That is
  `git describe` output for a tree ahead of the last tag. See above.
- **coffee-bar keeps the Mac awake.** That is the product.
- **A finding produced only by a scanner, with no reproduction.** Send the steps.
