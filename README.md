# MuLiN Creator — Connecting an AI Client

*한국어: [README.ko.md](README.ko.md)*

This is the distribution that lets AI tools drive a running MuLiN Creator. Creator has an
MCP (Model Context Protocol) server built in, and this folder holds the client side that
connects to it.

- This repository **is** the plugin — the tools, a connection diagnostic skill, and an
  engineering skill. Claude Code and Codex both install it from here.
- `scripts/Start-McpBridge.ps1` — the bridge. **It doesn't care which client
  points at it** — any other MCP client points at this same script.

Windows only. Because Creator itself is Windows only.

**You get it from GitHub** — `https://github.com/mxon-labs/mulin-creator`. It does not ship
inside the Creator installer. It's released separately, so a new Creator installer doesn't
refresh it — this side updates on its own schedule.

## First — Creator has to be running

The thing you're connecting to is a running Creator window. If it isn't up, nothing connects.

Launching Creator automatically starts the MCP server. It picks the first free port starting
from 29500, and the connection details are recorded in

```
%LOCALAPPDATA%\MXOn Corporation\MuLiN Creator\mcp\<port>.lock
```

**You never need to look at this file yourself** — the bridge reads it and finds everything
on its own. There's no need to type in the port by hand or copy a token.

**Creator's install path is never written down anywhere.** When you start Creator yourself,
the bridge finds that window. When a task needs a Creator of its own, the AI can start one
(`start_creator`) — the bridge looks up where the installer put it. So the only path that
ever goes into configuration is the bridge script itself.

The lock directory is **one per PC** (under the user's AppData). So even with several
Creator instances running, the lock files all collect in the same place. If more than one
is up, see "When more than one Creator window is running" below.

## Claude Code

Register the marketplace and install the plugin. Two lines.

```
/plugin marketplace add mxon-labs/mulin-creator
/plugin install mulin-creator@mxon
```

`mxon-labs/mulin-creator` is this distribution's GitHub repository. It's public, so no
account is needed. Claude Code fetches the repository itself — **you don't need to download
anything up front.**

What installing gives you:

- **Tools** — project, POU, ladder, variables, tasks, build, download. Their names read
  as `mcp__plugin_mulin-creator_mulin-creator__*`.
- **`/mulin-creator:engineering`** — the operating sequence. The AI automatically consults
  it for things like the fact that a ladder is a graph, or what to do when a dialog pops up.

Check whether it's connected with `/mcp`. If `mulin-creator` shows `✔ Connected`, you're
done — in the install id `mulin-creator@mxon`, the trailing `mxon` is the **marketplace**
(publisher) name, while the `mulin-creator` shown in `/mcp` is the name of the **server**
this plugin starts.

**Tool names differ depending on how you connect.** Installed as a Claude Code plugin they
read as `mcp__plugin_mulin-creator_mulin-creator__*`; other clients spell them their own
way, always carrying the server name `mulin-creator`.

### When a new version comes out

[CHANGELOG.md](CHANGELOG.md) records what changed in each version and which Creator it
needs. Read the entry before you upgrade — the two ship separately, so it is your call
whether Creator has to move too.

Installing **copies** the plugin into `~/.claude/plugins/cache/`. So even after a new version
lands in the repository, the copy doesn't follow along automatically. Two lines — refetch the
marketplace, then update the plugin.

```
/plugin marketplace update mxon
/plugin update mulin-creator@mxon
```

**Skip the first line and you won't even learn a new version exists** — Claude Code reads
the copy it fetched when you registered.

**The update only takes effect if the version number has actually changed.** If you run
the update and it reports *"already at the latest version"*, nothing was copied over even
though the files changed. In that case, uninstall and reinstall.

```
claude plugin uninstall mulin-creator@mxon
claude plugin install mulin-creator@mxon
```

**If you registered it through project configuration, you must specify the scope** — the
update's default scope is `user`, so an install registered via project configuration needs
to be targeted explicitly.

```
claude plugin update mulin-creator@mxon --scope project
```

## Codex

Codex installs from this same repository. Two lines, as on Claude Code.

```
codex plugin marketplace add mxon-labs/mulin-creator
codex plugin add mulin-creator@mxon
```

You get the tools and the skill. `codex mcp list` should show `mulin-creator` as enabled.

### When a new version comes out

Installing **copies** the plugin into `~/.codex/plugins/cache/`, so the copy doesn't follow
the repository on its own. Refresh the marketplace, then install again.

```
codex plugin marketplace upgrade mxon
codex plugin add mulin-creator@mxon
```

Then **start a new session** — that is where the updated tools and skills are picked up.

Codex's HTTP approach (`url` + `bearer_token_env_var`) isn't used — the URL is static, so it
breaks the moment the port changes. The bridge exists to eliminate exactly that problem.

## Other MCP clients

Clone the repository and launch the bridge over stdio. Call wherever you cloned it
`<repo path>`.

```
git clone https://github.com/mxon-labs/mulin-creator.git
```

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo path>\scripts\Start-McpBridge.ps1"
```

**Don't use a client's plugin cache as the clone** — those paths get rewritten on reinstall.
Pick up new versions with `git pull`.

## When more than one Creator window is running

An AI session **attaches** the windows it works in. With a single window running, the first
tool call attaches it. With several, **tell the AI which project** — "work in the
CoreLayout window" — and it attaches that window. If you don't, it shows you the windows it
found and asks.

A session can attach more than one window, for example to copy something from project A
into project B. Then every call names its window, so an edit meant for B can never land in
A. Several AI sessions can also work in the same window at once — one editing, another
watching values, say.

While an AI session is attached, Creator's status bar shows **MCP connected** with an icon.
Hover over it to see each connected client (name, version, folder, and when it last called).
To disconnect, end or close the AI session itself.

To pin a session to one window's port from the start, set an environment variable before
the session starts. You can find the port from `list_creator_instances` (ask the AI) or from
the lock file's name.

```powershell
$env:MULIN_MCP_PORT = 29501
```

## If the attached window disappears mid-session

The AI does not move on to another window by itself — an edit meant for one project must
not land in another. It tells you, and attaches the window again once you reopen it or say
which window to use.

## When it doesn't work

If no tools show up at all, the bridge process itself failed to start — check your
execution policy and security software, then look with `-Doctor`.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo path>\scripts\Start-McpBridge.ps1" -Doctor
```

It reports the lock directory, the list of lock files, whether each window responds, and
which window it would pick and why.
