# Features

A tour of what Console does in 1.5.0 (the screenshots are from 1.2.15). The
README keeps the short version.

## A chat that shows the work

![A chat while Hermes works](screenshots/1.2.15/chat-live.png)

Reasoning, tools and tasks appear in the conversation the way they do in Hermes
Desktop, in plain words, and fold into one quiet line when the turn ends. A
small island at the top names the profile and tells you, only when needed, that
something wants you.

Each chat can hide its tool calls or its memory updates between messages
(«What's shown» in the chat settings; Settings › Chat sets the default for
new chats, with both shown). Pending approvals are always shown. These
choices are kept on this phone only. «Don't stream replies», in the app
settings, shows each reply once it is complete instead of as it is written.

HTML cards in replies (`::preview`) appear automatically on new installations
and after upgrading. To require a tap, turn off **Show cards automatically**
in Settings › Chat. HTML attachments (`MEDIA:`) require a tap. A card may
connect to the Internet. A tap on a card lets its page send up to 500 UTF-16
code units directly to that chat. The gateway can keep the turn hidden, or
accept the text as guidance while busy. If guidance is unavailable, the
request can wait in the chat queue. Clients without hidden-turn metadata send
a normal visible message. Console shows an error if it cannot confirm
delivery. Only two inline HTML views run at once. Known limit: with
TalkBack, a card's buttons do not send; nothing is sent, and the composer
still works.

## Voice

![A voice conversation inside the chat](screenshots/1.2.15/voice.png)

Voice conversations happen inside the chat, with pause and end in the composer,
and dictation fills the message box. Speech can run on the phone, with an
on-device recogniser that is loaded ahead of time, or on your Hermes server.
GPT-Live is available when your server supports it.

## Home

![Console Home in the light theme](screenshots/1.2.15/home-light.png)

Now, Chats, Bots, Rooms, Cron and Tasks, each in three sizes, on a screen that
never scrolls. Now puts what needs you first, then what is running. Plan limits
name the provider they belong to.

## Bots and rooms

![A bot room with several profiles replying](screenshots/1.2.15/room.png)

Every Hermes profile is a bot with its own identity: a pet, an image, or a face
with a colour of your choosing. Talk to one, or to several in a room with
@mentions. Skills, tools and MCP servers are one row each, with a switch per
item.

A bot created in Bots introduces itself: Console makes its Bot Chat and sends
one short greeting, as Hermes Desktop does. Without a model provider ready it
says so and sends nothing.

Rooms are created from the phone with two to six bots, a lead and a purpose.
Team settings, continuing or discarding a paused discussion, drafts per thread
and an unread count in the room list follow Hermes Desktop.

## Projects, Git and agents

The projects center shows the projects of one bot or of all of them, with the
bot of each thread, and asks which bot runs a new thread or worktree. Git runs
on your server through the Dashboard, as in Hermes Desktop: changes, commit,
push and pull requests, and a «Last turn» view of what changed since the last
turn began.

Agents are a preview: Claude, Codex, OpenCode and others that run on your
server, through the Hermes Dashboard plugin `console-agents` (a version with
the personal mode; none is published yet). Settings › Agents installs and
enables the plugin («Activate», with the source and commit you give), switches
each agent, sets what they may do without asking and the usual folder, says
what a missing, old or signed-out agent needs, and updates the plugin (the
Dashboard then has to be restarted by you). A new chat then offers «Talk to»,
and agent threads are listed with the chats and among Home's recent ones (they
cannot be archived or pinned). An agent the server only offers with
«Everything» starts switched off and says, before it is turned on, that it may
act without asking. Where an agent has permissions you already granted it
(Codex's `allow` rules), the app says that those run without asking. Signing an
agent in happens on the server, with the command the app shows. When the server
has no room for one more agent or session, the app says to close or delete one
and takes you to «Server agents».
Read-only connections only read them; Gateway SSH has none. A shared server can
run them as a separate system service instead, configured on the server.

## Cron and Tasks

![Scheduled Cron jobs](screenshots/1.2.15/cron.png)

See and manage scheduled jobs, and move work across a Kanban board or a list.
Each job and task can be muted from its own notification.

## Models

![The Models screen](screenshots/1.2.15/models.png)

Pick a model for the chat, a profile or a bot from a list, edit the fallback
chain, and remove a provider completely when you are done with it.

## Terminal and files

![The SSH terminal](screenshots/1.2.15/terminal.png)

An SSH terminal, SFTP, inline viewers for PDFs, images and Markdown, and the
files Hermes generates, without leaving the app.

**Gateway SSH** is a way to connect, not a terminal: in the manual connection,
«Gateway SSH» reaches the Hermes gateway through the SSH connection itself,
with no Dashboard tunnel and no listening port on the phone, and a one-use
ticket for every request. The server's fingerprint is checked, and a changed
one asks for your review. It needs a Hermes with `hermes gateway tickets`
(checked against 0.23.4), the gateway already running for that SSH user, and
SSH forwarding allowed. Its limits:

- It works only while Console is in the foreground; leaving the app closes the
  SSH channels.
- Voice, extensions, Kanban, Console Agents, browser sign-in to the Dashboard
  and background updates are not available in this mode, and some views that
  cover all profiles at once may not be either.
- It has been run once on a computer against an isolated Hermes 0.23.4 and
  OpenSSH, not on a phone; model replies and changes on a real gateway are
  unverified.

## Notifications and widgets

A running turn gets a live notification with Stop. Approvals can be answered
from it. Launcher widgets (Now, Quick chat, Cron, Bots, Rooms, Tasks and Chats)
resize to show more of the same thing.

Replies to messages sent from somewhere else (Hermes Desktop, another device)
have their own choice in Notifications: «Always», «Only when I'm away» (the
default, and what earlier versions did: a notice unless that chat is on screen)
or «Never». It only works while Console can follow the chat, in front or
through its background service; nothing arrives once Android has closed the
app, and it has not been tested on a device yet.

## First run

![The first-run screen scanning a setup code](screenshots/1.2.15/first-run-code.png)

The first launch opens with the Console mark drawing itself, then a scan, a
confirmation and Home. A plain-words connection screen explains what is
reachable and what is not.

## More screens

| | | |
|---|---|---|
| ![Tasks list](screenshots/1.2.15/tasks-list.png) | ![Tools hub](screenshots/1.2.15/tools.png) | ![Document viewer](screenshots/1.2.15/documents.png) |
| ![Profile editor](screenshots/1.2.15/profile-editor.png) | ![First-run opening](screenshots/1.2.15/first-run.png) | ![Chat in the light theme](screenshots/1.2.15/chat-light.png) |

The screenshots use a fictional dataset. Screens vary a little by app version
and by what your Hermes server exposes.

## Privacy and security in detail

- **Self-hosted, no account.** Console talks to the Hermes servers you add and to
  nothing of ours: no Console account, no advertising SDK, no analytics SDK.
- **Credentials stay on the phone**, in the Android Keystore through
  `flutter_secure_storage`. The app opts out of Android backups.
- **Plain HTTP is for private networks only.** HTTPS is accepted anywhere; HTTP
  only to loopback, private-network, Tailscale and local names. HTTP to a public
  address is refused before anything is sent.
- **Optional locks:** App Lock with the device's biometrics, and read-only
  connections for a phone that must not change anything.
- **What leaves the phone:** your messages and attachments go to your Hermes
  server, which may send them to the model providers you configured there.
  Optional downloads (pets, voice models) contain none of your data. Scanning a
  code happens on the device.

See the [privacy policy](PRIVACY_POLICY.md) and the
[security policy](SECURITY_POLICY.md). Report vulnerabilities privately as
described in [SECURITY.md](../SECURITY.md), and never put keys, real
conversations or pairing codes in a public issue.

## License and independence

Original source is licensed [GPL-3.0-only](../LICENSE). Portions derived from
`rusty4444/hermes-android` keep their MIT notice. Dependencies, models, fonts and
artwork keep their own terms: see [NOTICE](../NOTICE),
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) and
[ASSET_PROVENANCE.md](../ASSET_PROVENANCE.md).

Console ("Hermes Console" on Google Play) is maintained by
[XPeta Lab](https://hermes.xpetalab.dev) as an independent project. It works with
Hermes Agent but is not affiliated with, sponsored by or endorsed by Nous
Research.
