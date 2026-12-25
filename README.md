# Turnspan

<img src="Assets/AppIcon.png" alt="Turnspan app icon" width="80" height="80">

Turnspan is a macOS workspace for your native coding agents. Follow Codex, Claude Code, Muse, Antigravity, and Grok sessions from one place and send follow-ups where the provider supports it. The session keeps using its own agent and subscription. Track quota and reset windows, then hand off work to another account when you reach your cutoff.

## Run on macOS

The packaged app requires macOS 14 or later on Apple Silicon and the provider apps or CLIs you want to use. Download the disk image from [Releases](https://github.com/nrylov/turnspan/releases), open it, and drag Turnspan onto **Applications**. For a per-user install, drag it to `~/Applications` in Finder. The app bundle in the ZIP includes the CLI at `Contents/Helpers/turnspan`.

To build from source with a Swift toolchain, run the following commands from the repository.

```sh
./scripts/package.sh
open dist/Turnspan.app
./dist/turnspan watch
```

To make the drag-to-install disk image from a local build, install [uv](https://docs.astral.sh/uv/) and run `./scripts/package-dmg.sh` after `./scripts/package.sh`.

Builds without a configured signing identity are ad hoc signed. macOS may request Files and Folders access again when an ad hoc build changes. For updates that retain a consistent app identity, set `TURNSPAN_SIGN_IDENTITY` to the same Developer ID Application identity in the signing Mac’s Keychain for each release. Keep the bundle identifier and install location consistent. The first build signed with that identity may still need a fresh grant. Set `TURNSPAN_NOTARY_PROFILE` to an existing `notarytool` Keychain profile to notarize and staple the DMG. [Apple’s code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)

To explore without provider sign-ins, run `open -n dist/Turnspan.app --args --demo` or `./dist/turnspan watch --demo`.

## Connect to a Mac Studio

Use the same Turnspan release on both Macs. Install `Turnspan.app` in Applications on the Studio, or put the release's `turnspan` executable in `~/.local/bin` there. The host helper is included in the app bundle. For a custom location, enter the absolute path to the executable under **Advanced**.

1. On the Studio, use [macOS Remote Login](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac) for the user who is already signed into the provider apps.
2. On the MacBook, confirm you can SSH into that account with a key. Verify the Studio’s host key when you first connect in Terminal. Turnspan uses the MacBook’s SSH configuration and known hosts.
3. Open Turnspan on the MacBook. Click **This Mac** in the toolbar, enter your SSH alias or `user@macstudio.local`, then click **Connect**. The same screens now show the Studio’s accounts, workspace folders, sessions, and queue. Select **Use This Mac** to switch back.

Prompts, provider commands, and updates to the dashboard run on the selected host. The Studio keeps its provider sign-ins and planner keys. Native provider windows and Terminal open on the host. In-app controls work for the same provider types as local mode. A turn running in a provider process attached to the SSH connection may end if the MacBook disconnects. An independently hosted provider session can be reopened when the connection returns.

## Android and iOS

[Turnspan Companion](mobile/README.md) supports Android, iOS, Linux, and Windows. It connects to the Mac over Tailscale and OpenSSH, reads existing sessions and subscription usage, and sends supported follow-ups. In Turnspan 0.23 or later, use **Pair a phone** in the toolbar to show a QR code and approve your phone.

## Conversations and commands

On macOS, choose **New session → Conversation**. In the companion app, choose **New conversation** in the Sessions toolbar. Conversation mode starts the selected native agent on the Mac in its own workspace. It uses that account’s existing sign-in and history follows the provider session. Repositories are selected in **Coding** mode.

Use the command button or type `/` in a composer to see suggestions for the provider and session mode. Prompt shortcuts insert text for you to review. `/compact` runs in Turnspan on a connected Codex thread or a shared Muse session. Commands marked **Copy for provider** run in the provider’s interface. The lists are a curated starting point. Use the native help menu for commands and skills specific to your installation.


## Compare subscriptions with Analytics

Open **Analytics** on either Mac and choose 7, 30, or 90 days. **Plan costs** stores the monthly USD amount you enter for each account. **Work per $100** divides each selected activity count by the current monthly cost prorated across the period. Cost is approximate when a plan changes mid-period.

Use **Log outcome** to credit finished implementation, review, planning, or coordination work. Tasks you mark complete in Coordinator also count. View quota windows, provider-reported token totals and cache reads, or observed additions and removals under **Trends**. Tool activity, successful checks, and detected commits give additional context. Session commits are counted when a provider tool records the commit hash or its command output confirms the commit. The separate Claude Git table reads local repositories for Claude co-author trailers and uses authored dates. Git trailers supply provider credit without identifying a subscription account. A turn or edit may represent very different effort across providers.

Turnspan reads dated local logs, including separate Claude profiles and identifiable desktop sessions. Cloud-only and missing metrics stay unavailable. Large and still-importing logs are marked **Partial**. Individual files above 128 MiB are read from the tail. Analytics stores daily aggregates in the selected host’s data directory and uses the same SSH connection in remote mode. Run `turnspan analytics --days 30` for the terminal summary or add `--json` for the report.

## Work in a project

**Workspace** is the starting view. Use **Add Project…** in the new-session project menu or **+** beside **Projects** to keep a folder in the sidebar. **Recent Folders** lists folders seen in earlier sessions. Choose one for a single session, or select **Add Current Folder to Projects** to keep it handy. Right-click an added project to remove it from the sidebar. Select a sidebar project to filter the session list and scope new drafts to that folder.

**New session** and **Handoff** open in the main window. Use the sidebar or **Back** to leave the composer. **New session** reopens your draft for the current Mac while Turnspan is running. To clear it, choose **Options → Discard draft**. Choose **Coordinate** to open the task queue for the selected project.

Open a conversation to see messages, commands, and edits in one timeline. Expand an activity row for details. Muse sessions use their meaningful title or the first prompt when Muse only provides a generated name. Use **Rotate** on an opened queue task to start a handoff with another account and preserve its dependencies.

## Start a development session

Choose **New session**, pick a project and subscription account, then write the prompt. Turnspan remembers the last account used on each host. **Start session** sends the first message directly in Turnspan for Codex, Muse, Antigravity CLI, and Grok. Claude starts a background job using the signed-in Claude Code profile on the selected Mac. Claude Code must already trust the project. An explicit desktop draft opens for review in the provider app and appears in Turnspan after you send it there and scan sessions.

Open **Options** for the session title, model, effort, launch location, and handoff notes. Models include the provider default, known or discovered choices, and **Custom model…** for exact IDs. Choose **Coordinator** to carry your prompt and project into the long-running goal form.

The Studio CLI takes the same settings over SSH:

```sh
turnspan run --workspace /absolute/path/to/repo --account claude-a \
  --model sonnet --effort high --title "Add tests" --task task.md
```

## Delegate with the coordinator

Enter a goal and pick a project in **Coordinator**.

- **Lead agent** opens the session setup, where you choose the account, model, and effort. The lead gets the full goal along with instructions to split it into subtasks, keep a checklist, verify milestones, and maintain a checkpoint for handoff.
- **Turnspan** uses the configured planning API to propose tasks, roles, and dependencies. Edit the draft and choose **Approve & delegate** to start ready work automatically, or **Queue only** to review individual assignments. Turnspan selects subscription accounts using quota, role preferences, and current assignments. An independent review excludes the known implementation provider.

Turnspan dispatches one queued task per project while the app is running. Open the launched session from the queue and choose **Mark complete** after verifying its work. That releases any dependencies. Codex, Muse, and Antigravity CLI open in Turnspan. Claude and Grok launch in Terminal on the host.

Use **Planner settings** to select OpenAI, Anthropic, or OpenRouter and save its key in the host’s macOS Keychain. **Draft plan** sends the goal to that API and incurs API usage. The lead session and dispatched coding sessions use their selected subscription accounts.

- [OpenAI Responses API](https://platform.openai.com/docs/api-reference/responses/create)
- [Anthropic Messages API](https://platform.claude.com/docs/en/api/messages/create)
- [OpenRouter Chat Completions](https://openrouter.ai/docs/api/reference/overview)

## Share session status with an agent

In an MCP client, add a stdio server using the absolute path to Turnspan's CLI. Run `turnspan accounts` to find the account IDs you want to share. For an app bundle, the CLI is at `Turnspan.app/Contents/Helpers/turnspan`.

```json
{
  "mcpServers": {
    "turnspan": {
      "command": "/Applications/Turnspan.app/Contents/Helpers/turnspan",
      "args": ["mcp", "--account", "codex", "--account", "claude-a"]
    }
  }
}
```

Use **Scan now** or `turnspan sessions --scan` to refresh the session list. The default MCP tools are read-only. An agent can list shared accounts’ sessions and inspect status, checklist, and recent work. Add `--include-messages` to allow excerpts from the last six messages.

To enable cross-provider actions, pass a project directory and the write options you want. For example, run this on the Mac that hosts your sessions to let Codex work with one Claude Code and one Muse profile:

```sh
codex mcp add turnspan -- "$HOME/.local/bin/turnspan" mcp \
  --account claude-a --account muse --workspace /path/to/project \
  --allow-reply --allow-start
```

**Send follow-up** uses the native route reported by the target session, such as Codex queueing, Claude background or Remote Control, or Muse session messaging. **Start session** supports all five providers. Claude Code starts a native background job, Muse starts a hosted session, and Codex, Antigravity, and Grok open their native CLIs on the host. Scan for the provider-assigned ID when a terminal launch returns without one. The same stdio server can be configured in other MCP clients. Use SSH stdio for a remote Mac.

## Continue work at a quota cutoff

1. In **Accounts**, set a stop percentage for each subscription. The initial cutoff is 85%. Sign in to each provider's CLI and refresh. You can enter usage manually if a CLI has no reading.
2. Ask the outgoing agent for a Markdown handoff. **Copy wrap-up request** produces a prompt that asks for the branch, work in progress, verification, and the first pending step.
3. From **Workspace**, pick **Handoff…** and describe the next task. Turnspan loads `.turnspan/handoff.md`, `.shiftdeck/handoff.md`, or `HANDOFF.md` from the workspace when available, and you can also load or paste notes yourself. Turnspan recommends keeping the current account below its cutoff. Choose **Switch now** to ask for a different one or select an account yourself.
4. Open the next session and review the prompt. After the new session starts, save its link or ID in Turnspan so you can reopen it later.

The subscription card and **Accounts** show the plan reported by the signed-in Codex, Claude, or Muse CLI. Use **Refresh** to check it again. When the CLI doesn’t report a plan, you can set a fallback label under **Accounts → Edit**. **Analytics → Plan costs** tracks what you pay independently.

Turnspan reads the available quota windows and tracks percentage points consumed per hour across observations of the same window. When choosing a new account, it weighs remaining quota, projected two-hour burn, reset proximity, and your preference order for the role. Accounts at or above their cutoff and accounts with expired or stale readings are omitted from automatic selection. An independent review can exclude the author's provider. Handoffs leave existing sessions and their history in their provider apps.

## Discover existing sessions

Open **Workspace** in live mode to browse recent sessions in the left sidebar. Sessions are grouped by provider and account. Search or filter by project or account, and use the toolbar's sidebar button to hide or restore session history. It stays available while you draft or work in a conversation. Repeated titles from the same account and project show the most recent session first. Expand **Earlier sessions** to reach the other conversations. The regular refresh updates the local inventory alongside usage. **Scan now** refreshes the inventory by itself, as does `turnspan sessions --scan`.

Drag the grip beside a provider heading, recent conversation, or bookmark to change its sidebar order. Recent conversations move within their account. The grip’s menu also offers **Move Up** and **Move Down**. Turnspan remembers the order for the selected Mac.

Click a folder under **Projects** to look through each enabled provider’s history on the selected Mac. Turnspan includes sessions from subfolders and from linked Git worktrees when the selected folder is a checkout root. Results keep their original account and working directory. The Sessions refresh button reruns the project search, and **Provider scan details** shows accounts it could not check. Use `turnspan sessions --project /path/to/project` from the terminal.

- Codex lists recent threads scoped to the machine running Turnspan. On the Studio, this includes threads opened from a MacBook through Remote Control. Save a full desktop link when you want to preserve the remote-host address. Turnspan matches that bookmark to the local thread by ID.
- Claude reads session records from each account’s CLI profile and any linked desktop data directory. Desktop metadata determines account ownership when several Claude installations write transcripts into the same CLI folder. **Open profile** activates the linked launcher, where you can select the session by title.
- Antigravity reads the desktop and CLI conversation indexes. Desktop conversations open Antigravity, where you select the matching title. Muse lists saved sessions through its session protocol and uses the running registry to offer terminal attach. Grok uses its local session list when enabled.

Imported session metadata stays in the same local store as your bookmarks. Discovery reads IDs, titles, workspace paths and timestamps from provider listings or indexes.

## Work in the session view

Choose **Workspace → Open in Turnspan** to open a conversation in the main window. Turnspan follows the available transcript as the native session continues. **Connect live** joins eligible provider sessions. **Resume saved** is a separate action for sessions that have stopped. **Back** returns to your previous view with the same search and filters. The expandable **Plan** panel follows the agent’s checklist and active work, and **Activity** shows additional tool and subagent records. Use the search menu in the conversation to find or copy the loaded conversation. Active in-app connections and drafts survive navigation while Turnspan is running.

Conversation links open in a preview pane. Web links can also open in your browser. Relative document links follow the session’s working directory, including on a connected Mac. Turnspan renders Markdown and source text and uses macOS Quick Look for PDFs, images, and common office documents. File and line links open at the referenced line. Web previews use a separate, temporary browsing session with scripts off.

- **Codex.** **Connect live** joins a thread already loaded in the selected profile’s Codex daemon. Send, steer, stop, and decide supported command and file approvals from the conversation. Other threads can be followed and accept **Queue follow-up** where Codex supports it. Choose **Turnspan** under **Open in** to start a new session.
- **Antigravity CLI.** Choose **Turnspan** to start an ACP session, or **Resume saved** to reopen a stopped CLI conversation. Stream replies, stop a turn, and decide tool permissions. Desktop conversations can be followed where local records are available and link back to Antigravity for controls.
- **Claude.** Turnspan follows the transcript and can queue follow-ups to running Claude Code background jobs matched by conversation ID in the selected account. Open Claude Code for approvals. Existing Claude Desktop conversations can receive follow-ups when Remote Control exposes their session ID and the selected CLI profile matches. Other desktop sessions are available through their local transcripts.
- **Grok.** Start a CLI conversation in **Turnspan** or use **Resume saved** for a stopped one. Use the in-app composer, tool approvals and stop control. Image attachments are available when the server advertises them.

Use `turnspan inspect ID` in an SSH shell to see activity, or add `--messages` for recent transcript text.

- [Claude Code background agents and permissions](https://code.claude.com/docs/en/agent-view)
- [Claude Code Remote Control](https://code.claude.com/docs/en/remote-control)
- [Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [Antigravity Agent Client Protocol](https://antigravity.google/docs/ide/extensions/acp/)

## Work with Muse inside Turnspan

Choose Muse under **New session** and leave **Open in** on **Preferred**, or choose **Turnspan**. Review the draft and send it from the in-app chat. It streams replies, formats Markdown, displays tool activity and subagents, and offers one-time approval, input, image attachments, queue, steer, and stop controls. Open the session menu to rename the session, configure a goal, or compact context. Expand the queue to reclaim a pending message or remove it. The Activity sidebar shows context usage, subagents, and background task controls. Replies can include headings, lists, tables, links, and code blocks with a copy button. The original Muse sandbox and approval policy still apply.

For an existing Muse session, choose **Workspace → Open in Turnspan**. **Connect live** joins an attachable native session by reading its current state and subscribing to updates. The original client can stay open. Use **Request controls** to ask Muse to grant sending and steering to Turnspan. If Muse keeps control in the original client, the live view stays connected. Terminal-only sessions remain visible from their transcripts. When Muse lists one as reachable, **Send message** uses its native session-messaging command. Muse can require an approval or reject an unverified sender. Steering and tool approvals for terminal-only sessions stay in Muse. Use **Resume saved** for a session that has stopped.

To start from the terminal with live attachment available, run `turnspan muse` in your project folder. It starts Muse on a provider-owned host and opens Turnspan’s text client on the same session. In the Mac app, choose the session and **Connect live**. Use `/controls` to request control back in the terminal, and `/quit` to detach. Review tool approvals and answer agent questions in the Mac app. Use `--workspace DIR` or `--account ID` to select a different workspace or profile.

- [Muse Code session protocol](https://dev.meta.ai/docs/muse-code)
- [Muse session hosting and attachment](https://dev.meta.ai/docs/muse-code/changelog)

## Run agents on a headless Mac

Run the CLI on the Mac that owns the checkout and provider sign-ins. From the MacBook, open an SSH terminal on the Studio. The example uses an SSH host alias named `studio` and assumes `turnspan` is on the Studio’s PATH. Use a persistent terminal multiplexer for sessions that need to survive disconnects.

```sh
ssh -t studio
tmux new -As turnspan
turnspan watch
```

After quitting the dashboard with `q`, run a continuation from inside the same tmux session.

```sh
turnspan cutoff codex 85
turnspan run --from codex --switch \
  --workspace /absolute/path/to/repo \
  --title "Continue the work queue" \
  --task next-task.md --handoff handoff.md
```

The CLI opens the routed provider TUI in the current terminal. Task and handoff files are read on the Studio. Open the native app on the Studio through Screen Sharing if you want its local desktop handoffs. From the MacBook, a saved Codex Remote Control link opens the same remote thread as long as Codex can reach its registered host. Turnspan preserves the link's host query and leaves the host selection for new desktop sessions to the provider.

The app and TUI refresh quota and recent sessions every two hours by default while they're open. For unattended polling after login, put the CLI at a durable path, then run:

```sh
./scripts/install-refresh.sh /absolute/path/to/turnspan
```

The launch agent checks whether a refresh is due every 15 minutes. It runs in the signed-in user's session by default and uses the provider sign-ins available there. Edit the interval in **Accounts**. To remove the job, run `launchctl bootout gui/$(id -u)/io.github.nrylov.shiftdeck.refresh` and remove `~/Library/LaunchAgents/io.github.nrylov.shiftdeck.refresh.plist`.

## Provider support

| Provider | Subscription readings | Session handoff |
| --- | --- | --- |
| Codex | ChatGPT usage via local app server | Opens a new draft in the desktop app or starts the terminal client. Reopens saved local and Remote Control thread links. |
| Claude Code | Subscription `/usage` via recent Claude Code, independently per CLI profile | Prefills a draft in Claude Desktop, or starts the CLI in the selected profile. Separate desktop launchers open their own profile with the prompt on the clipboard. |
| Antigravity | `agy usage --json` with CLI v1.5.22+ | Prefills the prompt in Antigravity. Choose the workspace in the app. The CLI is available for SSH. |
| Muse Code | `muse usage --json` when the server returns an allowance | Interactive terminal |
| Grok Build | `grok usage --json` when the local client has plan data | Interactive terminal. Enable the account when you use it. |

### Add or connect an account

Open **Accounts → Discover installed** to pick up clients already on the selected Mac. Open **Add account** to set up any supported provider. Use **Setup guide** to install a missing client, then **Open provider sign-in** to launch that provider’s official CLI sign-in. Use **Check setup** after you finish in the browser or Terminal.

Choose **Another Codex account** or **Another Claude Code account** when you need multiple subscriptions for the same provider. Turnspan suggests a separate CLI profile directory. You can also select a directory you already use. Codex uses `CODEX_HOME` and Claude Code uses `CLAUDE_CONFIG_DIR`. Sign into the account that belongs to that profile. Turnspan routes the extra Codex profile through its CLI or the in-app session view. Antigravity, Muse, and Grok use the local provider’s active sign-in.

To pair a separate Claude Desktop launcher with a profile, open **Provider settings** while editing that account. Choose the launcher and set its desktop data folder, typically an Application Support directory containing `claude-code-sessions`. For a discovered profile without a matching launcher, you can choose one manually. For live plan and usage, open **Claude Code sign-in** and authorize the same account in its separate CLI profile. On a remote Mac, **Copy sign-in command** gives you the command to run in a regular SSH terminal. Return to Turnspan and choose **Check setup**.

- [Claude Code command-line reference](https://code.claude.com/docs/en/cli-reference), [configuration profiles](https://code.claude.com/docs/en/settings), and [desktop deep links](https://support.claude.com/en/articles/14729294-open-claude-desktop-with-a-link), and [sending Cloud and Remote Control follow-ups](https://code.claude.com/docs/en/claude-code-on-the-web#send-follow-ups-from-the-cli)
- [Antigravity quota command](https://antigravity.google/docs/cli/commands/usage/) and [desktop features](https://antigravity.google/docs/features/?app=antigravity)
- [Muse Code documentation](https://dev.meta.ai/docs/muse-code) and [Grok Build](https://x.ai/build)
