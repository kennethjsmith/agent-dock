# Agent Dock

A hidden sidebar on the left edge of the screen for your Claude Code and Codex sessions in Terminal or iTerm2 on macOS.
Touch the left edge with the mouse and it slides out, like the Dock: one row per session, showing what
it's doing and for how long. Click a row to jump to that Terminal tab. Right-click a row for more.

When a session needs you, a small tab for it **peeks out of the left edge and slowly undulates
until you deal with it**. It never times out. Approvals and questions stay out until they're answered.
"Done" and "error" go away once you've looked at that tab. To avoid screen burn-in, the peek tabs
keep moving: they breathe in and out of the edge, and the whole strip drifts slowly up and down.

<p>
  <img src="docs/glass.jpg" alt="Glass skin: the panel and the peek tabs" width="100%">
</p>
<p>
  <img src="docs/midnight.jpg" alt="Midnight skin" width="32%">
  <img src="docs/daylight.jpg" alt="Daylight skin" width="32%">
  <img src="docs/neon.jpg" alt="Neon skin" width="32%">
</p>

| Status | Meaning | Stays flagged until |
|---|---|---|
| **Needs approval** | A permission dialog is waiting (shows the tool and command) | You approve or reject it |
| **Question** | Claude asked you something (AskUserQuestion, or an MCP tool asking for input) | You answer it |
| **Plan to review** | Claude finished a plan and wants a go-ahead | You respond |
| **Error** | The turn died on an API error (rate limit, auth, server) | You look at the tab |
| **Done** | Claude finished; shows the first line of its last message | You look at the tab |
| Working | Shows the current tool, e.g. `Bash: npm test` | (not flagged) |
| Idle | Nothing going on | (not flagged) |

**Dismissing without going to Terminal:** push a peek tab back into the edge. Drag it left with the
mouse, or swipe left with two fingers on a trackpad. You can also click the **×** that appears when you
hover over a tab, or right-click it. A short or sideways-only pull springs back. A dismissed "done" or
"error" counts as seen. A dismissed approval, question or plan stops peeking but stays flagged in the
panel until you answer it, and the next thing that needs you peeks out again. If you dismiss something
by mistake, right-click and choose **Bring back**. **Dismiss all** is in the same menu.

**Sounds:** a sound plays when a turn finishes (or fails) and another when Claude needs you, at most one
a second. They're under **Sounds** in the menu. Pick each one, or turn it off, under **When Claude
finishes** and **When Claude needs you**; choosing one plays it and closes the menu, and the ▶ at the end
of each row plays it without choosing it, so you can try a few. The list has macOS's alert sounds plus any
sound file you put in `~/Library/Sounds` (.aiff, .wav, .mp3, .m4a); **Add your own sounds…**, under the
slider, opens that folder.
The slider sets their volume, as a share of your Mac's volume, and plays a sample when you let go.
**Only for tabs you're not looking at** (on at first) works like the peek tabs: the Terminal tab in front
of you makes no sound, since you can see it. Turn it off to hear every one. Sounds go to whatever output
macOS is using. When nothing else is playing, a sound starts about a second late: some speakers (USB ones
especially) stay muted for the first half second of audio, which would swallow a short sound whole.

**Progress:** a working session shows a thin bar along the bottom of its row and a rough time left, like
`~3m left`. Nothing can know when a turn will end, so this compares the turn with your past ones (the last
500 are kept). The bar is half full once the turn has run as long as your typical turn, fills further as
it outlasts more of them, and never fills completely. The time left is how much longer your past turns
of at least this length went on. A turn longer than nearly all of yours says **running long**. It
starts showing once eight turns have finished.

**Ask Claude to report its steps** (off at first) makes the bar follow Claude's own plan. A hook gives each
new Claude session a short note (about 100 tokens) asking it to start its messages with a count like
`⏱ 2/5` when a request will take more than a minute. The row then shows `2/5 · ~3m`, timed by how fast the
finished steps went, and the bar is drawn brighter than a guess from history. You'll see the `⏱` lines in
your chats. Sessions already open get the note after `/clear` or a restart. Scripted runs (`claude -p`, or
a program driving claude) never get it, so their output stays clean.

**Ending a chat:** right-click its row or its peek tab. **Quit this chat** ends Claude and leaves the tab
open at the shell; **Close this tab** ends Claude and then closes the Terminal tab. Either way
`claude --resume` picks the chat up again. Claude is ended as `kill` would (SIGTERM), which Claude Code
handles by putting the terminal back as it was and exiting, so a turn that's running stops where it is.
If Claude hasn't gone after 5 seconds, or something else is still running in the tab, Terminal asks
before closing it, as it does when you close a tab yourself.

Right-click the panel (or use the ≡ / ⋯ button) for **Skin**, **Large size**, **Peek out when Claude needs you**,
the progress and sound settings, **Open at login**, and **Quit**.

Skins: **Glass**, **Midnight**, **Daylight**, **Neon**.

## Install

You need macOS 14 or newer, the Xcode Command Line Tools (for Swift 5.9 or newer; `git` needs them too),
and Claude Code or Codex CLI running in **Terminal.app** or **iTerm2**.

```sh
git clone https://github.com/kennethjsmith/agent-dock.git
```

Then double-click **`Install.command`** in the `agent-dock` folder (or run `./Install.command`). It:

1. builds `Agent Dock.app` from source and copies it to `~/Applications`,
2. adds its hooks to `~/.claude/settings.json` (after copying that file to
   `settings.json.before-agent-dock-hooks-<date>` next to it),
3. adds status hooks to `~/.codex/hooks.json` if your Codex configuration folder exists,
4. starts Agent Dock and enables Open at Login on first launch.

The first time, macOS asks whether Agent Dock may control Terminal: click **OK**. It needs that to read
the tab titles and to switch tabs (if you refuse, the panel shows an "Allow Terminal access" button that
takes you to the setting). Claude sessions that are already open start reporting the next time they do
something.

**Update:** `git pull`, then double-click `Install.command` again.
**Remove:** double-click `Uninstall.command`. It takes the hooks out, deletes the app, its login item,
its settings and its event files, and resets the Terminal permission.

Installing by hand instead:

```sh
scripts/build.sh --install                 # build, copy to ~/Applications, start
python3 scripts/install-hooks.py           # add the hooks (--backup-dir DIR to keep the backup elsewhere)
python3 scripts/install-hooks.py --remove  # take them out
```

Building locally means there's no download quarantine and no Gatekeeper prompt. The app is signed ad hoc
with a designated requirement of just its bundle id, so the Terminal permission survives rebuilds.

## Chats on another Mac

If you run Claude on another Mac inside tmux, from a Terminal tab here (`ssh -t othermac tmux …`), Claude
Dock can show those chats too, under the tab they're in. They're tinted, with a stripe and the host's
name, so you can tell them from this Mac's. Clicking one brings its tab forward and switches tmux to its
pane; Quit this chat ends it there.

1. Install Agent Dock, with its hooks, on the other Mac too.
2. Here, name the SSH host (as you'd type it after `ssh`, and able to log in without a password):

   ```sh
   defaults write com.ken.claude-dock remoteHosts -array othermac
   ```

   then quit and reopen Agent Dock. Its menu shows whether each host is connected.

Agent Dock keeps one SSH connection open to each host, running `AgentDock --feed` there. The feed
reports the tmux chats whose session is open from this Mac (or was last opened from it), once a second
while something changes. A chat goes under the tab whose `ssh` connection has its session open, matched
by the connection's source port, which tmux keeps in `SSH_CONNECTION`. `AgentDock --check-remote` tests
the connections without opening anything. `defaults write com.ken.claude-dock remoteTint -string 2BB3C0`
picks another tint.

## Privacy

Nothing leaves your Mac, except to the other Macs you name in `remoteHosts`, over SSH. Each hook event appends one line to
`~/Library/Application Support/Claude Dock/events/<session>.jsonl`: the event type, the tool and a short
summary of its input (a Bash command, a file name, a search pattern), the start of your prompt, and the
start of Claude's last message. The app deletes files older than three days. For the progress estimate
it keeps the start time and length of your last 500 turns in `turns.json` in the same folder.

## How it knows

Three sources, merged once a second (`SessionStore.swift`):

1. **Hooks** (`agent-dock-hook`, all `async` so they never slow Claude down, except a quick one at
   session start that hands Claude the step-count note, and only while that option is on). This is the only way to
   tell an approval from a question from "done", and it carries the details (tool, command, Claude's last
   message, error type). Hooks have no terminal of their own, so the hook walks up the process tree to the
   `claude` process and records its tty, which is how events get matched to Terminal tabs.
2. **Terminal tab titles**, read with raw Apple Events (`TerminalBridge.swift`). Claude Code puts ✳ in the
   title when idle *and while a permission dialog is up*, and a spinner (◐ ◑) while working. So "approval
   pending, then the title spins again" means you approved it. This also covers sessions that started
   before the hooks were installed.
3. **The transcript tail**, for what no hook reports: you rejected a permission (`"toolDenialKind"`),
   pressed Esc (`[Request interrupted by user`), or Claude wrote a `⏱ 2/5` step count. Only a `⏱` at the
   start of a line in Claude's own messages counts; the transcript also holds copies of messages sent to
   the API, and subagents' messages, which don't.

Without the hooks (for example where managed settings don't allow them) it still lists every session and
shows working and done from the tab titles, but can't tell an approval from a question.

Running `claude` processes come from `sysctl` (`Sources/ClaudeProcess`, shared by the app and the hook).
The native installer's process is named after its version, e.g. `2.1.332`, so it's matched by its path
`~/.local/share/claude/versions/`. What's been checked is remembered per process id *and* name: a claude
started in a new tab is briefly the shell that's about to become it, under the same id.

Why raw Apple Events and not AppleScript: `NSAppleScript` off the main thread spins the main run loop
from the wrong thread (timers fired on a background thread and crashed), and the per-tab AppleScript
took ~750 ms. Five bulk `get` events take ~40 ms on a background queue.

## Limitations

- Terminal.app only. Sessions in other terminal apps are listed but can't be focused or have their tab
  closed (Quit this chat works), and get no title-based status.
- It reads Claude Code's tab-title glyphs and transcript markers, which aren't a public interface, so a
  Claude Code update can break part of the detection.
- Approval detection has been checked with simulated hook events more than with real prompts.
- Chats on another Mac: tmux only, and a session opened from two tabs here goes under one of them.

## Development

Building, the tests, the debugging flags and a map of the source files are in
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Later

Other screen edges · a global hotkey · focusing sessions in other terminal apps.

## Codex CLI

In macOS Terminal, run `codex` from your project folder to start a chat, or
`codex resume` to pick an earlier chat. Open another tab for another session.
Session titles show a small ChatGPT logo for Codex and a Claude logo for Claude Code. If the desktop artwork is unavailable, the labels are CX and CL. Desktop chats aren't tracked.
With Codex's shared server, hooks have no Terminal tab. The Dock uses the
default tab title spinner to detect work and completion. Keep the title's
activity indicator enabled. Tool details and approval alerts require hooks
that can be associated with a tab.

Install.command adds status hooks when your Codex configuration folder exists.
If you set up Codex later, run `python3 scripts/install-hooks.py --codex` and start
a new chat. Review the Agent Dock hooks if Codex asks. These hooks report starts,
prompts, tool use, approval requests and stops to the same local event files as
Claude Code. They don't approve requests. An interrupted turn may still show as
working until the next event. Claude's progress note and transcript checks don't
apply to Codex. Remove just these status hooks with
`python3 scripts/install-hooks.py --codex --remove`.


## Compatibility

Upgrading from Claude Dock keeps your preferences and session history. The original bundle identifier and event folder remain in use. Restart existing CLI sessions after upgrading so they pick up the new hook paths.

If Karabiner-Elements is installed, Agent Dock updates the local variable `agent_dock_iterm_codex_until` while Codex has focus in iTerm2, or a tab there shows a Claude or Codex chat on another Mac (`remoteHosts`). Custom keyboard rules can use this timestamp to detect that focus.

## License

[MIT](LICENSE). Agent Dock is an independent project with no affiliation with Anthropic or OpenAI. Provider logos are loaded locally from installed desktop apps.
