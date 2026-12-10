## Console 1.5.0

Rooms with team settings, projects across every bot, direct SSH to the Hermes
gateway and a preview of server agents. It also carries the fixes prepared as
1.4.5, which was not released on its own. New features that need a newer
Hermes Agent stay unavailable, and say so, on a server that does not offer
them.

**New**

- **A new bot introduces itself** in its Bot Chat when you create it in Bots, as
  in Hermes Desktop. Without a model provider ready, the app says so and sends
  nothing.
- **Rooms you set up from the phone.** Create a room with two to six bots,
  with a name, a lead and a purpose. Continue or discard a paused discussion;
  drafts are kept per thread and the list counts unread replies.
- **Projects for every bot** in one view; a new thread or worktree asks which
  bot runs it.
- **Folder and branch of a chat.** Optionally pick a project, a folder or a git
  branch before the first message, or later in the chat settings. Switching a
  branch always asks first and is never forced.
- **«Last turn» in Git** shows what changed since the last turn the phone saw
  begin.
- **Gateway SSH.** Connect straight to the Hermes gateway over SSH, with no
  Dashboard tunnel. It needs `hermes gateway tickets` (checked against
  0.23.4), a running gateway and SSH forwarding allowed. It works only in the
  foreground: no voice, extensions, Kanban, Console Agents, browser sign-in or
  background updates in this mode.
- **HTML cards** in replies run automatically and may connect to the Internet.
  Settings › Chat can switch directive cards to tap-to-run. Attached HTML
  still waits for a tap. A tap on a card can send a short prompt directly to
  its chat, hidden on supported gateways. Full-screen HTML has weaker network
  blocking and asks before opening a tapped link in the browser.
- **Choose what a chat shows:** «Tool calls» and «Memory updates», for new
  chats and per chat. Pending approvals are always shown.
- **Replies to messages sent elsewhere:** «Always», «Only when I’m away» or
  «Never». It starts on **Only when I’m away**, which keeps the notices you
  had before: a reply in a chat Console follows raises one unless that chat
  is on screen. Choose «Never» to silence those sent from another device.
  Notices arrive only while Console can follow the chat.
- **Notifications that show the message** (#233), while «Hide notification
  details» is off; code and common keys, tokens and passwords are left out.
  With App Lock on and Console not in front, neither the message nor the chat's
  name is shown.
- Archive several conversations at once, «Don't stream replies» for a chat,
  links in agent questions and approvals that open and copy, and silent replies
  that stay hidden.
- **Agents, preview.** Claude, Codex, OpenCode and other agents of your server,
  through the Dashboard plugin `console-agents`: switch them on in Settings ›
  Agents (with «Activate», permissions and a usual folder), start them from
  «Talk to» on a new chat and find their threads in the chat list. It needs a
  version of the plugin with the personal mode, which is not published yet, so
  «Activate» asks for its address and commit. Each agent says what it lacks and
  what to do, including a missing or expired sign-in (the command to copy and
  «Check again»; the conversation is kept). The plugin can be updated from the
  app; the Dashboard then has to be restarted. Their threads are also among
  Home's recent chats. Agents that may act without asking start switched off
  and say so before you turn them on. Where you already granted an agent
  permissions of your own, the app says that those run without asking.

**Fixed**

- The lock screen no longer names the chat in approvals and questions.
- With a password sign-in, the first request after the Dashboard dropped your
  session no longer fails.
- After a long cut, on servers that have not moved to the gateway-hosted
  Dashboard, an idle chat reads its history again instead of keeping a hole.
- A turn lost in a server restart no longer blocks the chat: you can discard
  it.
- A connection cut while sending no longer says the message was not sent while
  Hermes could be running it; sending or stopping after a long cut works again.
- After three refused sign-ins in a row the app stops retrying and asks you to
  sign in.
- A standalone Dashboard with a local token opens the live chat.
- A message queued from another device is shown once on reopening the chat.
- The text you are reading stays where it is when a turn ends.
- The speech server connection no longer follows redirects, which could hand
  your token to another address, and an unreachable server ends with an error.
  If yours only works through a redirect, put its final address in Settings.
- Address tickets and tokens are kept out of log lines.
- Full-screen HTML pages: crash guard, silent dialogs, no links opened by the
  page itself.
- The system navigation bar follows the app's theme (#235).
- A profile's pet is read again when you come back to it, and counted phrases
  in the translated languages use their singular and plural forms.

**Known limits**

- Gateway SSH has been run once on a computer against an isolated Hermes and
  OpenSSH, not on a phone; model replies and changes on a real gateway are
  unverified.
- Agents: the app's code and Settings › Agents (as an automated test) have been
  run against the plugin itself on an isolated Hermes 0.23.4, with simulated
  agents; later changes and the other screens only against a simulated Dashboard
  and plugin. Nothing with a real agent account or on a device. Their
  threads cannot be archived (the agents service has no way to) or pinned.
- Not yet checked on a device: the notices for messages sent elsewhere, the
  lock-screen change, and the scroll position at the top of a new chat and
  under the reaction bar. The chat's reaction to a long cut has no automated
  test.
- Opening a chat while Hermes is starting a queued message can show that
  message twice until the reply finishes. Nothing is sent twice.

The full list is in `CHANGELOG.md`.
