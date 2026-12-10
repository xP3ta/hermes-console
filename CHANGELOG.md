# Changelog

All notable public changes are documented here. Internal QA/profile artifacts
are not releases.

## 1.5.0 (14050) — not released yet

Console 1.5.0 brings rooms with team settings, projects across every bot, a
«Last turn» view in Git, direct SSH to the Hermes gateway and a preview of
server agents: Claude, Codex, OpenCode and others that run on your server.
It also carries the fixes prepared as 1.4.5, which was not released on its
own. New features that need a newer Hermes Agent stay unavailable, and say
so, on a server that does not offer them.

### Added

- *A new bot introduces itself.* Create a bot in Bots and Console makes its Bot
  Chat and sends, once, «Hey, tell me about yourself!» in the app's language, as
  Hermes Desktop does. If the bot has no model provider ready, nothing is sent
  and the app says so; a bot that already has a Bot Chat is not sent anything,
  and a message that may not have arrived is never sent again. Not for bots
  created from Profiles, on another server or through the Dashboard on an older
  Gateway.
- *Choose the folder and branch of a chat.* Before the first message of a new
  chat you can pick a project, another folder of the server or a git branch;
  afterwards, from the chat settings. It is optional: send without choosing and
  nothing changes. Switching a branch always asks first and is never forced.
  Hidden on read-only connections, Bot Chats, rooms and servers without
  projects.
- HTML cards (`::preview`) run inside replies automatically. Turn off
  **Show cards automatically** in Settings › Chat to run them by tapping.
  Attached HTML files (`MEDIA:`) still require a tap. A page may connect to
  the Internet. A tap anywhere on a card lets its page send a short prompt
  directly to its chat (once per tap). On supported gateways this is a hidden
  user turn. Busy chats can take it as guidance or queue it. Full-screen HTML
  has weaker network blocking and asks before opening a tapped link in the
  browser. Known limit: with TalkBack, a card's buttons do not send (nothing
  is sent; use the composer).
- *Archive several conversations at once*, with confirmation.
- *Choose what a chat shows between messages.* Settings › Chat › «In new
  chats» has two switches, «Tool calls» and «Memory updates», both on, so
  nothing changes until you turn one off. Each chat can change them in its
  own settings («What's shown»); a chat you changed keeps its choice, and
  «Same as new chats» gives it back. The choice is kept on this phone. Pending
  approvals are always shown.
- *«Don't stream replies»*, a chat setting, off by default.
- *Links in agent questions and approvals* can be opened and copied. Opening
  one never answers or approves anything.
- *Silent replies* are not shown, read aloud or notified. In Bot Chat this
  follows Hermes' own Bot Chat rules. In any other chat only an exact
  `[SILENT]`, `NO_REPLY` or `NO REPLY` reply is hidden, and a closing
  `[SILENT]` or `NO_REPLY` line is dropped; a reply such as «Silent.» is
  shown. A failed turn is always shown.
- *Gateway SSH.* Under «SSH» in the manual connection, «Gateway SSH» talks
  to the Hermes gateway through SSH itself, with no Dashboard tunnel and no
  listening port on the phone: chat and the Dashboard's data travel inside one
  SSH connection, with a one-use ticket for each request. The server's
  fingerprint is checked, and a changed one asks for your review. It needs a
  Hermes with `hermes gateway tickets` (checked against 0.23.4), the gateway
  already running for that SSH user, and SSH forwarding allowed.
  - It works only while Console is in the foreground; the SSH channels close
    when you leave the app.
  - Voice, extensions, Kanban, Console Agents, browser sign-in to the
    Dashboard and background updates are not available in this mode, and some
    views that cover all profiles at once, and importing a profile, may not
    be either.
  - One end-to-end run on a computer, against an isolated Hermes 0.23.4 and
    OpenSSH, covered the connection, reading data and one live call. It has
    not been tried on a phone, nor with a model's reply or with changes made
    from the app on a real gateway.
- *Replies to messages sent elsewhere.* In Notifications, choose «Always»,
  «Only when I’m away» or «Never» for replies to messages that were not sent
  from this phone. It starts on «Only when I’m away», which is what earlier
  versions did for every reply: a notice unless that chat is on screen on
  this phone, so updating takes no notice away. «Always» also raises one in
  the chat you are reading; «Never» silences replies to messages sent from
  another device or app, while replies to your own messages keep their
  notices. The general and «Replies» switches still come first; rooms,
  approvals, questions and errors keep their own rules.
  - Console must be following the chat, or its background service able to
    check it: nothing arrives once Android has closed the app, and missed
    replies are not recovered later.
  - On the gateway-hosted Dashboard, a reply the server does not attribute to
    a message, in a chat this phone did not start the turn in, counts as sent
    elsewhere. Older servers keep the previous reply rules. A message sent
    before updating may be counted as sent elsewhere: with the default it
    still raises its notice.
  - While Console is in front but locked by App Lock, a reply to a message
    sent elsewhere raises no notice.
  - The «finished» notice of the background check follows the «Replies»
    switch and each chat's own silencing, like every other reply notice.
  - Not tested on a device.
- *Rooms you set up from the phone.* Create a room with two to six bots that
  can take a seat, with a default name, a lead and a purpose. A room's team
  settings show its context. A paused discussion can be continued or
  discarded. Drafts are kept per thread. The room list counts the replies you
  have not read.
- *Projects for every bot.* The projects center can show the projects of all
  your bots together, with the bot of each thread. A new thread or worktree
  asks which bot runs it.
- *«Last turn» in Git.* Besides uncommitted changes and the branch, the Git
  panel can show what changed since the last turn began, as Hermes Desktop
  does. The starting point is recorded when the phone sees a turn begin, in the
  open chat or in a session it is following. A turn that began while the
  phone was not listening has no starting point; the view then says so and
  shows nothing, never a guessed diff.
- *Agents, preview.* The coding agents of your server (Claude, Codex,
  OpenCode and others the server knows) can be used from Console through the
  Hermes Dashboard plugin `console-agents`. It needs a version of the plugin
  with the personal mode; none is published yet.
  - *Settings › Agents.* When the Dashboard does not have the plugin,
    «Activate» installs and enables it through the Dashboard's plugin API,
    with your usual sign-in and after a confirmation that names what is
    installed. Where it comes from is an advanced field (an address Hermes can
    clone, and a full commit) that starts empty unless the build set it.
    Installed, each agent shows its state and a switch, how to install it or
    sign it in (commands you run on the server; the app never runs them), what
    agents may do without asking («Ask», «Edits» or «Everything», the last one
    after a confirmation) and the folder new threads start in.
  - *What to do next.* An agent that is missing, older than the plugin needs
    (with the version it needs), signed out or switched off says what to do,
    with the command to copy when there is one. The app asks for the states
    when the screen opens, when you come back to it, every minute and with
    «Check again». A refused or failed activation shows Hermes' reason and the
    next step.
  - *Signed out or expired.* Such an agent can still be chosen. On a server of
    your own its thread shows «Not signed in», the command to run on the
    server (`claude auth login`, `codex login`, `opencode auth login`…), to
    copy, and «Check again». The conversation is kept: after signing in you can
    continue it or start a new one. The app never signs an agent in.
  - *Updating the plugin.* Settings › Agents can install a newer commit of the
    plugin over the installed one, after a confirmation: Hermes only does this
    as a forced install, which also accepts what its scan marks with caution.
    The Dashboard has to be restarted to run the new version; the app says so,
    also when the server reports that a restart is due, and cannot do it.
  - *«Talk to» on a new chat.* With at least one agent switched on and able to
    start, or only waiting to be signed in, a new chat offers Hermes or an
    agent, and a folder. What you had typed moves to the agent's thread;
    nothing is sent until you send it. Attached files do not go to agents. With
    no agent, a new chat looks as before.
  - *In the chat list.* Agent threads appear in Conversations with the agent's
    name, and can be opened, renamed and deleted there (read-only connections
    only open them). In Conversations they belong to the main bot's list, and
    one older than the Hermes chats loaded so far appears when its page does.
    They also appear among Home's recent chats, dated with them, with the
    agent's name and folder (no live state there). They cannot be archived,
    because the agents service has no way to archive a thread, nor
    pinned, and they are not in the chat switcher of wide screens. «Server
    agents» in the projects center and in each project stays as a shortcut.
  - *When an agent fails.* The app says in its own words when the earlier
    conversation could not be opened (with «Start a new chat»; the old one is
    kept), when the agent cannot keep the chosen permission mode, refuses to
    start, does not open the chat or cuts a very long answer, and gives the
    agent's error number when there is one. An approval that is no longer
    valid is closed and said to be cancelled.
  - *Agents that may not ask.* Agents the server only offers with «Everything»
    (Gemini, Qwen, Kimi, Copilot, Cline and Antigravity in the current plugin)
    start switched off, and switching one on says first that it is not
    guaranteed to ask for permission.
  - *Rules of your own.* When the server says an agent has permissions of yours
    already granted (today Codex, with its `allow` rules), «Ask» and «Edits»
    still apply, and Settings › Agents and the thread say that what you already
    allowed in that agent runs without asking.
  - *Plugin switched off.* If the plugin is disabled in the Dashboard while you
    use it, the app says so instead of retrying; once it is back on, it connects
    again at the next refresh or «Retry». The line the plugin leaves in an open
    thread is shown in the app's language, as is the one saying it stopped an
    agent to make room; its other lines stay in English.
  - *Server limit.* When the server has no room for one more agent or session,
    the app says to close or delete one and takes you to «Server agents». An
    open thread still shows its history, and asks again before your next
    message.
  - *Any Dashboard sign-in.* Through the plugin in personal mode, the sign-in
    you already use works, user name and password included. A shared server
    that runs the agents as a separate system service still needs a native
    sign-in or a loopback Dashboard token, and says that this connection
    cannot use them. The app shows its installation steps, including the ones
    that need sudo, only for such a server, under Settings › Agents and from
    the notice of an agent that is not signed in; it installs nothing of that
    service.
  - *Where your sign-in goes.* Your sign-in, and the one-use agents ticket
    bought with it, go only to the Dashboard you added: no Console Agents
    request follows a redirect, neither the checks and the ticket request nor
    the live connection that carries the ticket. And only over https, over
    Tailscale while the VPN is on, or to this phone's own localhost (an SSH
    tunnel). An agents address typed under Advanced still comes first, and,
    like port 9131 of an http Dashboard reached over Tailscale when there is no
    plugin, takes only a native sign-in or a loopback token.
  - Gateway SSH connections have no agents. The app's own code and Settings ›
    Agents (as an automated test) have been run against the plugin itself on an
    isolated Hermes 0.23.4, with simulated agents; what was changed afterwards,
    and the other screens, only against a simulated Dashboard and plugin.
    Nothing with a real agent account or on a device.
- *Notifications that show the message* (#233). With «Hide notification
  details» off, a chat or Bot reply, a scheduled job's result and a room's
  replies now carry the whole message: its start in the shade, the rest when
  you expand the card (up to about 1,000 characters). Code and common keys,
  tokens and passwords (including those in a link) are left out, and a reply
  with nothing readable says it is ready. The switch is now in Notifications
  as well as in Security; it stays on until you turn it off, and the lock
  screen still shows only who and the state (Android's own lock-screen
  setting decides the rest). With App Lock on, a notice posted while Console
  is not in front shows neither the message nor the chat's name, and an
  approval there offers only Deny. Rooms skip silent replies. The «finished»
  notice posted when Console finds a turn over while it was in the background
  now carries the reply too, under the same rules; before, it only named the
  chat.

- *Choose which browser opens a link* (#242, #243, thanks to rafael-telles).
  Settings › Chat › «Open links outside»: off keeps Console's own browser,
  on sends the address to the phone's browser, with its sessions and logins.
  A long press on a link row opens it in the other one.
- *Swipe to archive as a setting* (#244, thanks to rafael-telles). Choose
  what the swipe on a conversation does; in the Archive it restores, never
  deletes.
- *Hide the Stop action of notifications* (#236, #237, thanks to learn2000).
  Settings › Notifications › «Stop action»; on by default.
- *Scheduled posts in a room* (#238). A cron post is no longer shown as if
  you had written it: it sits on the left with the job's name and a
  «Scheduled» badge, and does not count as your own message for unread, quotes
  or attention.

### Fixed

- *A dropped Dashboard session is signed in again at once.* When the Dashboard
  refused the stored session (for instance after a restart on a server without
  `dashboard.basic_auth.secret`), Console kept the emptied cookie and the first
  request failed. With a saved password it now signs in and repeats that
  request.
- *The lock screen no longer shows the name of a chat in approvals and
  questions.* Where Android hides notification content, an approval or a
  question shows only who asks and that it waits, also in rooms; a scheduled
  job, goal or task shows only where it comes from and its state. Not checked
  on a device yet.
- *A long cut no longer leaves a hole in a chat.* When the server can no
  longer replay everything that happened during a cut, an idle chat reads its
  history again, and a chat whose turn is still running asks Hermes at once,
  where it can, whether that turn already ended, instead of waiting. This
  concerns servers that have not moved to the gateway-hosted Dashboard. How
  the chat reacts has no automated test and has not been tried on a device.
- *Watching a turn from another surface after a cut.* On servers that have not
  moved to the gateway-hosted Dashboard, a chat following a turn started
  elsewhere stayed frozen after losing the connection until the turn ended. It
  follows it again, including what was written during the cut when the server
  can replay it.
- *A turn lost in a server restart no longer blocks the chat.* Where Hermes
  keeps the queue itself (the Dashboard hosted by the gateway), a turn lost in a
  restart left the next messages waiting for ever. A notice now offers to
  discard it, after asking; the lost text is never sent again.
- *A connection cut while sending.* The app said the message had not been sent
  while Hermes could be running it. It now follows the turn and, if delivery
  cannot be proven, says so, puts the text back in the composer and sends
  nothing on its own.
- *Sending or stopping after a long cut.* When Hermes had let the session go,
  the message or the Stop failed; the app now takes the session up again.
- *A rejected sign-in.* The app stops reconnecting on its own after three
  refusals in a row and asks you to sign in.
- *Full-screen HTML pages* are shown with the same crash guard as the in-app
  browser, their dialogs are silenced and they can no longer open links
  outside the viewer by themselves: a link you tap asks first.
- *A standalone Dashboard on the same computer.* A Dashboard running on its
  own, reached with its local token, could show the list and the history but
  asked for a sign-in to open the live chat. The live chat now opens.
- *A message queued from another device.* Reopening a chat whose next
  message was queued on the server showed that message twice while the
  agent worked. It is shown once, under the reply, marked as queued.
- *A profile's pet* is read again when you come back to that profile, so a
  pet changed or removed elsewhere in the meantime is shown as it is now.
- *The text you are reading stays where it is.* If you scroll up to read
  while the agent works, the text under your eyes no longer moves when the
  turn ends, when a queued message starts or ends, or when the history is
  reloaded afterwards. This now also holds at the very top of a new chat:
  a blank band the height of the folded activity card stays above the first
  message until you scroll down. And with message reactions turned on, the
  reaction bar that appears under a reply when its turn ends no longer
  moves the text above it. These two cases have not been tested on a device
  yet.
- *Diagnostics.* Log lines no longer keep `ticket`, `token` or
  `access_token` values from addresses.
- *Your speech server's token.* The connection to a remote speech-to-text
  server no longer follows a redirect. Before, a server (or something in front
  of it) that answered with a redirect could send the app to another address,
  which then received the token and could receive your audio. If your speech
  server only works through a redirect, put its final address in Settings.
- *A speech server that cannot be reached.* When the connection to it was
  refused, rejected or never answered, the check or the dictation could stay
  waiting for ever. It now ends with an error.
- *Counts in the eight translated languages.* Phrases with a number now use
  each language's singular and plural forms where they were missing (for
  example «Waiting on 1 subagent» in Portuguese, German, French and Italian).
  In English, German and French the shortened tool count at the end of a turn
  now reads «Tools: 6» («Outils : 6» in French). In Chinese, Japanese and
  Korean the «close all tabs» and «show all tabs» labels carry the number at
  the end.
- *The system navigation bar follows the app's theme* (#235). Under a dark
  Console theme on a phone or system set to light (or the reverse), the bar
  at the bottom stayed light grey or black on Android 14 and older; it now
  takes the theme's background and readable buttons on every screen, and
  stays black under the video and zoomed-page viewers. On Android 15 and newer
  the app already draws under the bar: its buttons, and the translucent band
  Android adds behind three-button navigation, now follow the app's theme.
  No screen moves.
- *A chat archived with a draft stays archived* (#241, thanks to
  rafael-telles). It no longer comes back in «UNREAD» or in Home, and a draft
  kept under the previous id of a compressed chat keeps its row without a
  second tile.
- *No false «not confirmed» after sending* (#239, #240, thanks to N-point-N).
  A send is only reported as unconfirmed when the whole transcript was read,
  also on servers without the Desktop gateway.

### Known issues

- If you open a chat while Hermes is starting a queued message, that
  message can appear twice until the reply finishes or the chat refreshes.
  Nothing is sent twice and nothing is lost. Hermes Agent 0.23.4 does not
  say which stored message the running turn belongs to, and guessing could
  hide a message that really was sent twice, so both are shown. This case
  has not been tested on a device.

## 1.4.4 (14036) — 2026-11-23

Console 1.4.4 is a corrective release for 1.4.3, with two additions: /steer in the composer, and the
memory provider of a profile can be chosen and configured from the phone, as
in Hermes Desktop. It still talks only to the Dashboard.

### Added

- *Memory provider settings.* The Memory screen shows the active provider
  apart from the one selected, with its readiness, and the built-in
  MEMORY.md / USER.md layer that no provider replaces. Choose the provider
  from the server's list and fill in the settings its plugin declares.
  Credentials are write-only and never shown; «Full config…» and OAuth
  connect appear when the provider has them. Hermes keeps one external
  provider active at a time: choosing another replaces it in that role. A
  server without these routes says so and is not written to.
- *Traffic in the local diagnostic (#226).* The diagnostic report you export
  by hand now includes how much the app talked to your server in the last 48
  hours: requests and bytes per kind of route, WebSocket messages and
  reconnections, in the foreground and in the background. It keeps no
  addresses, identifiers or content, and is counted on the phone only.

- */steer from the composer.* Typing `/steer <prompt>` (or `/s`) guides the
  turn in flight without cutting it, the same as the queue's steer button.
  With no prompt it shows the usage line; with nothing running the prompt
  goes as the next message, as in Hermes. A normal message sent while the
  agent works still waits in the queue.

### Fixed

- *A message shown twice while the agent worked.* A message that reached
  the running turn as a correction was shown as its own bubble and again,
  sometimes several times, under «Added while … was working» until the turn
  ended. It is shown once.
- *Files the in-app browser cannot draw (#232).* A PDF, an archive or an
  office file left the spinner turning with «Open in browser» disabled. A PDF
  now opens in the app's viewer; anything else says it cannot be shown here
  and offers the system browser and a retry.
- *A download that stops arriving* no longer leaves an image as a skeleton
  for ever or keeps later images waiting behind it.
- *Attachments you sent* can be retried after a timeout or a moment offline,
  and their preview offers Share and Save.
- *Chat previews no longer blink or jump* when a chat with pages, notes or
  PDFs is opened: files already on the phone are drawn at once, and a page
  preview keeps its page until its picture is ready. The changed-files line
  under the last reply no longer comes and goes, and reopening a chat no
  longer flashes its last message. An HTML page downloaded for the first
  time holds the place of its preview while it arrives, instead of growing
  when the file comes.
- *The summary under a reply* («Worked · 6 commands · Used 51 tools») is
  one quiet line of small text, like «Memory updated», instead of a tall
  two-line capsule; it shortens its counts before it cuts anything. Opened,
  its steps are plain lines hanging from the connector, without outlined
  pills.
- *The self-improvement notice* («Self-improvement review: Skill … patched»)
  is a small one-line receipt like «Memory updated», not a block of large
  text; tap it to read all of it. A patched skill is named once, not twice.
- *A long folder scrolls.* The folder opened with «Open folder» from a
  file of a reply could not be scrolled past the first screen.
- *A step that failed says so.* A command that exits with an error, or a
  tool whose result reports a failure, shows as failed in the steps of the
  turn and in its summary, as in Hermes Desktop; it used to show as done.
  A turn that ended with a failed step reads «Completed with errors».
- *Less repeated reading (#226).* After every reply the app downloaded the
  newest page of the chat twice and the whole session record once; it now
  reads the page once and the record at most once a minute. Measured on a
  phone over 20 replies: about a third of the REST traffic it used before.
- *The profile strip in Conversations* appears at once with its last counts
  instead of filling in face by face, and the list reads activity at most
  once per second while an agent is busy.
- *Rooms.* Every queued message keeps its own record, so a message and its
  files waiting for the server survive Android closing the app; a file is
  uploaded once per message; a message that lost its file returns to the
  composer.
- *Messaging.* With no profile picked, calls no longer name `default` (on a
  Dashboard launched for a named profile that reached another bot's
  credentials). Credential fields never teach the keyboard; Save and Test no
  longer overlap; a slow server still loads the page; a gateway that stops
  answering is not reported as restarted.
- *Background updates.* A never-run cron job of another profile, a room with
  unread pages, a Kanban board switch and an edited connection endpoint are
  all followed without waiting for the long backstop.
- *Bots.* Dismissed delivery failures stay dismissed per bot; a covered bot
  chat stops polling; `moa.*` events that arrive while a chat recovers are
  kept.
- *Activity.* A bot token or a drive-relative path is never shown as a skill
  name; reading a skill file is not counted as loading the skill.
- *Terminal.* Back to the shell lasts for the live connection only; Compose
  text is given back when the link was already dead; a localhost link tapped
  in a terminal opened from Herdr agents goes through the SSH profile.
- *Browser over SSH.* Uploads are forwarded intact while the channel opens,
  and a page from elsewhere asks before sending the browser to the server's
  loopback.
- *Files.* The editor stays open with its unsaved text when the panel's
  folder or session changes, and leaving the chat with unsaved text (Back, a
  new chat, another conversation, the menu, the dock, a notification) asks
  «Discard changes?» first. The Views menu follows the panels a chat can
  open.
- *Local storage.* Every write of an encrypted file uses its own temporary
  file, and transcripts an older version kept in secure storage are moved to
  encrypted files after launch, without waiting for their chats to be opened.

## 1.4.3 (14035)

- The chat's Views button selects the layout. Open Terminal, Files, Changes
  or Browser from the three-dot menu. Panels can fill the display and return
  to the previous layout.
- Terminal uses the chat's rounded controls and keeps Herdr and the login
  shell in separate sessions that you can switch between.
- Tool activity is grouped into expandable rows that stay readable on
  narrow screens.
- Files uses a single surface, supports creating folders over SFTP and
  scopes server text previews and edits to the chat. Creating a file checks
  the latest server state first. Changes closes an old diff when the chat
  moves to a different folder.
- Local chat drafts, outbox and cached history use encrypted files. Room
  attachments, messaging setup, and background updates have been improved.
- Android finds legacy secure-storage entries by key, avoiding a bulk decrypt
  when recovering drafts or cleaning up local data.
- Android decodes notification avatars at icon resolution to limit memory use.

## 1.4.2 (14023) — 2026-11-20

Console 1.4.2 is a corrective release. It fixes signing in again, rooms,
attachments and the viewers, brings several chat behaviours in line with
Hermes Desktop, and uses less memory and less data in the background. It
still talks only to the Dashboard.

### Fixed

- *Rooms, Bots and Cron stuck on «Could not load» after signing in again.*
  When the Dashboard session had expired and you signed in again, Home kept
  showing «Could not load» (and Bots stayed empty) until the app was
  restarted. Every connection that had stopped on «sign in again» now
  reconnects as soon as the sign-in is saved, also the one of the background
  service, and also when the new sign-in uses another password or another
  sign-in method.
- *«The turn could not be saved».* A chat whose first read of the phone's
  secure storage failed kept refusing to send until you left and came back.
  The send now reads it again.
- *One slow room no longer hides every room.* The room list is the
  server's own list and nothing else, as in Hermes Desktop: no room's
  conversation is read to list it. Bots reads the list again every 10 s
  while it is on screen, when the connection comes back and after a room is
  disbanded; a read that fails keeps the list shown. A row shows its name,
  members and age; its preview and its working / needs-you state are what
  the room showed the last time you opened it in this session.
- *A room's conversation is read while the room is open.* A room not opened
  yet in this session says it is loading until its first read, and nothing
  in it counts as seen before it is on screen. On servers that push room
  changes (`groups.changed`), an open room updates on the push.
- *Files posted in a room* through the room's own store can be opened, saved
  and shared (they only said «open it on Hermes Desktop»).
- *An image attached through Files is an image*: it shows its thumbnail in
  the composer and in the message, and the model sees it. Images can be up
  to 25 MB, as the server allows.
- *Your message no longer shows what Hermes adds for the model*: the
  «Attached Context» block and the «Image attached at …» lines with server
  paths are gone from the bubble, the prompt list and Copy, and are not sent
  again when you edit or regenerate.
- *A generated image is drawn once*, not as an empty broken box above the
  picture.
- *3D models.* Compressed models (Draco, Meshopt, KTX2 textures), the usual
  «light» web exports, stayed grey for ever; they now draw, with decoders
  packed in the app. Nothing is fetched from the network.
- *A viewer never stays blank.* A model, diagram, page, image, PDF, audio or
  video that cannot be shown says why and keeps Open with, Share, Save and,
  when it can help, Retry.
- *Approvals asked in parallel* wait in a queue instead of replacing each
  other, and come back complete when a chat is resumed.
- *A slow start of a turn* is no longer reported as failed after two minutes
  while Hermes keeps running it.
- *Deleting a chat whose turn is running* stops the turn first, also from
  the bulk cleanup in Settings.
- *Cron.* «Run now» no longer shows an error when the job takes more than a
  few seconds; a run in flight shows as running and can be stopped; the
  editor sets what a job does with the runs it missed; on a server with
  several profiles the default profile lists only its own jobs.
- *Webhooks and MCP servers* added or removed from a profile's page act on
  that profile.
- *The glow of the send and stop buttons* is no longer cut to a square.
- *Lists that never answered* (profiles, rooms, projects, tools) stop
  waiting at 30 s, as on Desktop, and offer Retry.

### New

- *Slash commands complete their arguments* (for example `/personality`),
  and commands that only make sense in a terminal leave the palette.
- *Tool progress*: a running MCP tool shows its percentage and message.
- *Notices from the agent* are shown in the chat and stay until cleared when
  Hermes marks them so; a renamed chat changes its title at once; the review
  summary appears in the transcript; context figures update during a turn.
- *A provider that is not set up* leads to the Models screen.
- *Settings › Security › Messaging access*: approve or revoke the people who
  asked to talk to your agent from a messaging platform.
- *Settings › System*: run the server's doctor and security audit and read
  their output.

### Lighter

- *Memory.* The chats kept for a fast start no longer live in the phone's
  secure storage, which Android loads whole into memory: they are kept in
  encrypted files, and Home, the attachment cleanup and the Cache screen no
  longer decrypt everything stored. This is aimed at the out-of-memory
  closes some phones had.
- *Background data.* The background service follows the Kanban board's
  events instead of downloading the whole board every cycle, and Home no
  longer downloads every room's conversation once a minute.
- *Diagnostics.* The diagnostic export says which kind of secure storage
  operation failed (type and count only, never content).

### For contributors

- The pairing QR and the setup commands point at a tagged version of the
  setup script (`setup-v1.6.0`).
- Pull request checks run in parallel shards.
- Room parsers are tested against a snapshot of every room shape the server
  sends.

## 1.4.1 (14022) — 2026-11-18

Console 1.4.1 fixes the problems reported on the 1.4.0 Reddit thread: rooms
that disappeared, Projects ignoring the active profile, Home staying offline
after a late VPN, and adds the text size setting that was asked for. It also
makes a chat recover without losing or repeating text after the app was away
or the network dropped, and restores the on-device dictation download. The
chat also gets a lighter look and a new Usage screen. It still talks only to
the Dashboard.

### New

- *Chat look.* A lighter icon family across the app. The reply sits in a soft
  bubble; when a turn ends, a line at its foot says how long it worked and how
  many tools it used. The composer keeps the model and the work in progress in
  one compact row, and delegated work and tasks live in a single capsule.
- *Usage.* Chat settings › Usage shows the session's context (used / window,
  by category), its model and its token figures. **See all usage** opens a
  screen with cost, tokens and plan limits, by day, provider and model, over
  24 hours, 7, 30 or 90 days; touch a day in the chart to read its figure.
  The figures are the server's own.
- *Permissions* moved from the composer to Chat settings › Permissions.
- *Model sheet.* Think and Fast are small switches; plan limits moved to
  Usage. Favourites stay.
- *Previews in the chat.* A file the agent delivers shows itself in the
  reply: web pages and SVG drawn, Markdown formatted, PDFs with their first
  page, and now diagrams and 3D models too. A `mermaid` code block is drawn
  as a diagram; `.mmd` files and `.glb`/`.gltf` models (up to 24 MB, to turn
  and pinch) open in the viewer. At most two live previews run at a time;
  the rest load when you reach them. Diagrams and models are drawn on the
  device, with no network access.
- *PDF viewer.* A cited PDF opens inside Console, page by page; touch a page
  to zoom.
- *Faces across devices.* A face made in Studio for a profile is saved with
  the profile on the server and shows on your other devices with Console.

- *Text size.* Settings › Appearance › Look & Feel now has a text size control
  (85–150 %, 5 % steps, live preview, Reset). It combines with Android's text
  size and never caps it. 100 % is the size Console used until now.
- *Menu by swiping, now a choice.* The menu opens from the button at the top
  of Home, Conversations, Chat and Mission Control. Swiping from the left
  edge to open it is a switch in Settings › Appearance › Look & Feel, **off**
  by default, also after the update: the left edge is left to Android's Back
  gesture and to scrolling wide tables sideways. Turn it on to swipe as
  before; the choice is kept.

### Fixed

- *Chat recovery.* After returning to the app or a network cut, paragraphs
  and tool steps already shown no longer disappear, and the reply is not
  duplicated when the stored turn arrives. A turn that ended while the app
  was away closes by itself, and a turn started from another device shows up
  live in an idle chat.
- *Sending.* A message whose delivery was not confirmed is not resent
  automatically: it stays in the queue as «delivery unknown». When the
  session is not confirmed as live, Console resumes it before sending.
- *Queue.* Queued messages wait while the session is busy elsewhere and are
  sent when the server reports it idle.
- *Sub-agents and background processes* keep showing as running when you
  return to a chat whose turn has ended; they are no longer shown as
  «Stopped» while they work.
- *Dictation.* Downloading the on-device dictation model works again; since
  1.4.0 it failed when the download reached 100 % (#227).
- *Rooms.* One room the app cannot read no longer empties the whole list or
  hides **New ▸ room**: the other rooms stay, a notice says how many could not
  be loaded and offers **Retry**. A room that fails for a moment keeps its last
  copy, marked as not updated. Messages with files sent from Hermes Desktop are
  shown with the file names (open them in Hermes Desktop; Console does not
  download them). Rooms in round 3 or later, members without an explicit
  target and member rows with extra fields are read. A server without rooms
  is reported as such. Bot Mode and room alerts skip only the room that fails.
- *Projects follow the active profile.* Every project request carries the
  profile, the list reloads when the profile changes, and a project, menu or
  dialog opened in one profile keeps acting on that profile, including the
  chats it opens. **Move to project** lists the projects of the
  conversation's own profile. Hiding an automatic folder hides it only in the
  current profile.
- *Folders whose chats are not listed.* When Hermes counts chats in a folder
  that it does not list (automated runs, sub-agent or empty sessions), the
  folder now says so and points to Conversations › Automation instead of
  saying it has no chats.
- *Home after a late connection* (for example a VPN that comes up after the
  app). Home checks again by itself (1, 2, 4, 8 s, then every 15 s) while it is
  visible, checks right away when the chat connection comes up, shows offline
  as soon as Android reports the network lost (also when a check was already
  running) and online again at the first check that succeeds after it
  returns. Its status check now asks the Dashboard's public status without
  signing in, so a sign-in that could not be renewed with the VPN off no
  longer reads as «online». With a password-protected Dashboard, the list of
  chats can take up to a minute longer to refresh after an outage.
- *Less repeated text in a streaming reply.* With Hermes 0.23.1 or later, a
  reply chunk the server sends twice (a superseded attempt, a second
  connection, a replay after a reconnection) is shown once. Older servers
  behave as before.
- *Links to files.* A Markdown link that points to a file on the server
  (`[the note](/path/note.md)`, also relative to the session's folder) opens
  the file in the viewer instead of showing a blocked-link notice.
- *Cited pages and drawings.* An `.html` or `.svg` file opened from its name
  in a reply is shown rendered, with the source one touch away, instead of
  only as source text.
- *HTML preview.* A page whose script declares its own `open` function (a
  dialog helper, for example) stayed almost blank in the viewer: Console's
  guard on `window.open` made the browser engine reject the whole script. The
  guard now lets the page define it; pop-ups stay blocked.
- *Confirmation dialogs* no longer cut off their buttons (Spanish, German,
  French, Portuguese and Italian, also at the default text size): the text
  scrolls and the buttons stack when they do not fit.
- *Large text.* The chat composer stays compact with Android at 200 %, and the
  empty Home screen scrolls clear of the dock. At the largest text size the
  menu shows «Console» whole under its logo instead of cutting it, and on a
  short landscape window (a Fold's cover screen) Projects scrolls its loading
  message and its empty pane instead of overflowing them.

### Known limits

- The Home recovery was checked on an emulator with its network cut, not with
  the Tailscale Android app.
- Files in rooms cannot be downloaded from Console.
- Faces made in Studio are shown by Console only, not by Hermes Desktop.
- The line at the foot of a turn loses the duration when the chat is reloaded.
- Models billed by subscription show no cost in Usage.
- 3D models: only glTF (`.glb`, self-contained `.gltf`); a link to a file
  whose path has spaces does not open.

## 1.4.0 (9812) — 2026-11-10

Console 1.4.0 adds a workspace (terminal, Git, browser, artifacts) next to the
chat and shows what the agent is doing live. With the app closed, the
opt-in background listening works as in 1.3.1 (continuous Cron, Kanban and room
alerts), and a running turn is also followed for up to 30 minutes and its end
announced without that opt-in (not under App Lock); Console uses no Firebase or
third-party service for notifications. It still talks only to the Dashboard.

### New

- *Workspace.* The chat options sheet puts Terminal, Git and an in-app browser
  one tap away. The SSH terminal is full screen, with an extra key row and
  automatic reconnection. The Git review screen lists changed files, shows the
  diff per file and stages, unstages and commits locally (no push, no PR). The
  browser opens web (http and https) links inside the app and never runs scripts that talk back to it.
- *Artifacts.* The images, files and links of a conversation in one view, plus a
  view across recent conversations.
- *Tablets and foldables.* From 840 dp wide, chat and workspace sit side by side.
- *Subagents.* Parity with the official app: failed delegations are kept, pause
  and Retry, nested children, a tappable **Subagents n/N** card in reloaded
  chats (list, detail, **Open conversation**) and the live detail of a running
  subagent.
- *New look for the running turn.* A **Working m:ss · N tools** card with a window
  of at most four actions, a tree connector, grouped repeated tools, small grey
  live reasoning and a final **Worked …** fold.
- *Keep connection while working in the background.* On by default, off with App
  Lock. A short foreground service of type dataSync, bounded to the running turn
  (30 minutes at most), with one notification and a Stop action.
- *Digital assistant.* Console can be chosen under Default apps > Digital
  assistant app ([#217](https://github.com/xP3ta/hermes-console/issues/217)).
- *Bot desktop viewer and takeover over noVNC* (experimental; not yet checked on
  a real bot display).
- *Haptic feedback* setting in Appearance, on by default.

### Changed

- The chat no longer jumps down while you read earlier messages; **Go to end**
  appears instead.
- Connection errors behave like Hermes Desktop: no connection wording before five
  minutes of real outage, then one persistent notice; unconfirmed messages get a
  Retry card.
- Notification handling hardened after two security reviews: lock checks and
  alerts dated in the future rejected.
- *Launcher widgets in the app's theme.* Now, Chats, Cron, Tasks and New chat are
  drawn by the app in the active theme (colours, font and glass), at the exact
  size of their cells and at the system text size. Allow, Deny and every row are
  still native buttons that TalkBack reads with their content. New chat can grow
  to two rows.
- Home screen widgets load by themselves and no longer show a false working state
  in the background; with App Lock they only offer **Open**.
- Fewer loading flickers: lists keep their rows while refreshing and the chat
  skeleton waits 180 ms.

### Fixed

- Windows native server paths
  ([#215](https://github.com/xP3ta/hermes-console/issues/215),
  [#216](https://github.com/xP3ta/hermes-console/pull/216)).
- The tablet drawer and **Go to** navigation
  ([#218](https://github.com/xP3ta/hermes-console/pull/218),
  [#219](https://github.com/xP3ta/hermes-console/pull/219)).

### Restored

- *Opt-in background listening (as in 1.3.1).* Settings > Notifications >
  "Listen in background" is back with the same preference: Cron, Kanban and room notices reach you with the app
  closed, and it resumes after a reboot or an update if you had it on. It uses
  `remoteMessaging` on Android 15+ and `dataSync` on Android 14 and older, and
  never starts without the switch. With App Lock on, those notices carry no
  content. The Bots and Rooms launcher widgets stay retired.

### Removed

- *Bots and Rooms launcher widgets.* They leave the widget picker; a launcher
  removes one already placed when the app updates. Now still shows who needs
  you and who is working.

### Known limits

- Not yet verified on a real device: the Android 16 Live Update chip, haptic feel
  and Doze with the screen off.

### Thanks

- **Lucas Oliveira** ([@lucasliet](https://github.com/lucasliet)): the bot desktop
  viewer over noVNC (PR #210).
- **mikyan**: Windows native server paths (#215/#216).
- **xgooz3x**: the tablet drawer and **Go to** fix (#218/#219).

## 1.3.1 (9650) — 2026-10-25

Console 1.3.1 fixes named profiles, completes nine languages and follows Hermes
0.22.4. It still talks only to the Dashboard.

### Fixed

- *Named profiles.* Chats of profiles with a name open, show their history and
  keep new messages again; the false **Messages missing** warning is gone.
- *Attachments.* Sending a photo or file no longer asks for a confirmation of its
  own, as on Hermes Desktop. Read-only mode still blocks uploads.
- *Foldables and tablets.* In the medium-width layout, cancelling or accepting a
  dialog (delete a chat, YOLO) no longer closes the chat behind it.
- *Sign-in notice.* **Session expired · Sign in** clears itself when the connection
  returns. A socket whose one-time ticket is refused is retried once with a fresh
  ticket before it counts as a failure.
- *Chat list.* A chat no longer stays on **Working…** after the app is closed and
  reopened during a running turn.
- *Chat list on return.* When the app returns to the foreground the list checks its
  live connections, so a running turn, even one started from another client, shows
  as **Working…** without opening the chat.
- *Chat stuck on Offline.* After a single refused ticket the chat reconnects by
  itself, or with Retry.
- *Setup help freeze.* Pressing Back on the guided setup help no longer freezes
  the app (Android reported it as "not responding"); it closes the screen.
- *Startup recovery screen* follows the device language.
- *Permission modes and generic chat titles* (Kanban task, Scheduled task,
  Conversation) were shown in Spanish in other languages; they follow the app
  language.

### Languages

- The whole interface in nine languages: Spanish, English, German, French, Italian,
  Brazilian Portuguese, Japanese, Korean and Chinese, including notifications,
  Android widgets and shortcut, schedules, relative times, error messages and voice
  controls and narration.

### Hermes 0.22.4

- Restoring a checkpoint lists the files it left untouched.
- A plugin update blocked by the security scan shows the verdict and findings.
- Provider limits are read from the model catalog when the session has none.
- A Hermes that runs behind the gateway and withholds its session token gets a
  clear message.
- Bot Mode lists only the bots of the selected instance.

### Under the hood

- The last Gateway code paths are removed; chat, history and deletes use only the
  Dashboard.

### Thanks

- **Lucas Oliveira** ([@lucasliet](https://github.com/lucasliet)): Brazilian Portuguese
  translation
  ([#212](https://github.com/xP3ta/hermes-console/pull/212)).
- **Rafael Telles** ([@rafael-telles](https://github.com/rafael-telles)): localized
  session titles
  ([#211](https://github.com/xP3ta/hermes-console/pull/211)).

## 1.3.0 (9630) — 2026-10-21

Console 1.3.0 talks only to the Dashboard. The first start is two clear options
and a code to scan, the connection is steadier, and several chat and file
problems are fixed.

### New

- *Two doors on the welcome screen.* **I already have Hermes** opens the camera,
  with the setup command shown under it; **I don't have Hermes yet** opens the
  **Install Hermes** help. The command prints the address, username, password and
  a QR code, and scanning the code connects Console.
- *Connect manually.* Type the address, the username and the password the setup
  command printed. Nothing else is asked.
- *Recover your access.* Run the setup command with `--new-access` to get a new
  password and code; Console's sign-in page shows the exact command for your
  system.
- *A clear finish.* The **Connected** screen stays on for a moment (a shorter
  one with reduced motion) and then the first chat opens by itself. A tap on a
  button or going back there stops the wait.
- *A logo on Home and in the side menu.* The Console logo sits next to the Home and side-menu titles. From
  25 October to 2 November it is a pumpkin, and from 20 December to 6 January
  it wears Rudolph's nose and antlers.

### Changed

- *Console needs the Dashboard.* Console 1.3.0 talks only to the Dashboard. A
  connection that only had the Gateway shows as offline until the Dashboard is
  running. Console tells you and takes you to the same guided page: paste one
  setup command on the computer and scan the code. The existing connection is
  updated, not duplicated, chats and settings on the phone are kept, and the
  Gateway and the things that use it are not touched.
- *No network search.* Console no longer looks for Hermes on your Wi-Fi.
- *First-start polish.* Calmer, smoother animations on the welcome and Connected
  screens (still when the phone asks to reduce motion), and a clearer outline on
  controls in the light themes.
- *A connection that recovers.* One state (connected, reconnecting, offline,
  sign-in needed) is shown the same way on Home, Conversations and chats. A chat
  whose connection dropped reconnects by itself when its wait ends, and the
  notice offers **Retry**. An expired Dashboard sign-in is told in plain words
  with a **Sign in** button instead of a technical error.
- *Less waiting and less background work.* Settings no longer waits for the Hermes
  update check, the voice recogniser loads on first use of the microphone, and a
  Conversations list covered by another screen stops polling.
- *Chat details.* Sending while Hermes is working is a live correction, as in
  Hermes Desktop. A very long thought is capped to part of the screen and scrolls
  inside its own box. A queued message no longer reappears as a draft in the
  message box.

### Fixed

- A brand-new chat no longer shows a false "missing messages" warning.
- Images and files from named profiles load again, and a web page is never
  saved as a file.
- A message that cannot be drawn shows a short notice with a button to copy its
  text, instead of turning the whole chat grey; a file link with non-English
  letters in its path no longer turns it grey either (#208).
- Archive, pin, rename, the hidden/unread switches and delete send the
  preconditions that newer Hermes servers require, so they are no longer
  rejected (#204, #205).
- A new chat under a profile other than the default sends again (#200, #201).
- A live conversation of another profile no longer shows up as activity in the
  profile you are looking at.

### Documentation

- *Connecting needs only the Dashboard.* The README and the docs now describe
  the Dashboard-only flow: run one command from the published
  [hermes-setup](https://github.com/xP3ta/hermes-setup) on the computer (it
  installs the official Hermes only if it is missing, keeps the Dashboard on
  behind a password at a private address and starts it with the computer), then
  scan the QR code it shows in Console, or choose **Connect manually** with the
  address, username and password it prints. Tailscale is recommended for a
  server on the internet. No pairing code, Gateway or `API_SERVER_KEY` is
  needed.
- *Cleaning up an older install.* The docs say how to remove the Mobile Bridge
  and how to close the Gateway port an older helper opened to the network.
- *Setup options now documented.* The docs name the setup command's
  `--new-access` option (a new password; exact command in the README) and the
  `--retire-gateway-exposure` option that removes only the Gateway exposure an
  older helper left.

### Thanks

- **Luke Manning** ([@ManningWorks](https://github.com/ManningWorks)): a new chat
  under a non-default profile sends again
  ([#200](https://github.com/xP3ta/hermes-console/issues/200),
  [#201](https://github.com/xP3ta/hermes-console/issues/201)).
- **Rafael Telles** ([@rafael-telles](https://github.com/rafael-telles)): session
  writes (archive, pin, rename) carry the mutation fence that current Hermes
  versions require
  ([#204](https://github.com/xP3ta/hermes-console/issues/204),
  [#205](https://github.com/xP3ta/hermes-console/issues/205)).
- **@oeyhaga**: the grey screen on a file link with a non-English path
  ([#208](https://github.com/xP3ta/hermes-console/issues/208)).

## 1.2.15 (9540) — 2026-10-12

Console no longer needs the Mobile Bridge: it talks to Hermes' own Gateway and
Dashboard, and a new first run is "scan a code and you are on Home". The rest
of the release makes Console read like Hermes Desktop and feel calmer: the
assistant's work is told inside the chat, voice lives in the composer, Home is
a board of sized widgets, the dock is a plain tap bar, every profile has one
identity everywhere, and notifications say what is happening in plain words.
It also keeps the work of the earlier 1.2.15 builds: Bot Mode opens instantly,
chats open right away and can be searched, and dictation no longer loses what
you said.

Needs Hermes' Gateway and Dashboard reachable from the phone. The current
setup helper (one line per system, see the README) needs Console 1.2.15 or
newer.

### New

**First run and connection**
- *Scan and done.* The first launch opens with the Console mark drawing itself,
  then one action, **Scan code**. The code is confirmed in plain words before
  anything is saved, then checked with a ring that completes only as the real
  checks do (the address, the chat key, the Dashboard sign-in). One sentence and
  one action for each thing that can go wrong: a code that is not Console's, a
  Hermes already saved, an address the phone cannot reach, a rejected key, a
  read-only connection. The camera is asked for only on the scan screen, and
  pasting the code is the way out when it is denied. The opening plays once per
  process and a touch ends it; reduced motion and battery saver show the end
  states.
- *The setup helper's commands, in the app.* "I don't have a code" shows the numbered recipe
  with the helper's line for the system you pick, ready to copy or send to the
  computer. The app only shows the commands; it never runs anything there.
- *A pairing link can carry the Dashboard sign-in*, so a single scan connects
  both services.
- *The connection screen in plain words.* One question per block (where is your
  Hermes, access, options), advanced settings folded, one "Test connection" that
  answers in a sentence with the technical detail behind "Details", and Save
  below a list that fades out above it. Your Hermes is a list of connections,
  with use, default, test and remove in each row's menu.
- *Upgrading from a bridge-era install.* On the first launch after updating, the
  app checks each connection's Dashboard once, deletes the bridge secrets it
  kept, and tells you, once, if a connection still needs its Dashboard sign-in
  and how to remove the bridge from the computer (one line). The migration saves
  each step before the next, so an app killed halfway repeats at most one step.

**Chat**
- *The turn tells itself in the conversation, like Hermes Desktop.* While Hermes works you see one status line with a timer, its current thought, the tool in hand and the task list with its progress, at a readable size. When the turn ends it folds into one or two quiet lines ("Thought for 9s · 3 commands", "Tasks 4 of 5") that open on a tap. Older turns read the same way.
- *Plain words for tools.* "Running command", "Edited file", "Searched web" instead of internal tool names, in every place that names a step. Every tool Hermes ships has a phrase in both languages.
- *The island.* The top of a chat, a bot chat and a room is a small island with the profile's, bot's or room's name and a status dot, and the mascot standing still on top of it. It grows to one line with one action only when something needs saying (it needs you, a turn failed, the connection dropped, something happened in another chat) and shrinks back. A notice with a title, an action and a dismiss takes a second line instead of cutting its words. In-app notices appear there, so nothing sits over the composer any more.
- *What a conversation has alive outside its turn* shares one card, and the island says how many things are alive and grows into it.
- *In-conversation search* (magnifier icon, or `/find` and `/buscar`) that ignores case and accents, steps through matches and can look through older messages.
- *Scrolling.* The jump-to-bottom button shows how many new messages there are, and when you come back to a chat a "New since you left" line marks where you stopped.
- A reply is signed with the name the island shows, in its own colour, lifted to a readable contrast when that colour is nearly as dark as the page.
- *Attachments and generated files:* images and files you sent show up again when you reopen a chat (they used to appear as text). Files created by tools (audio, images, documents) appear in the reply and in Artifacts.

**Voice**
- *The conversation happens inside the chat.* A thin status line above the composer says what is going on (listening, working, speaking, paused) with one action, and Pause, the contextual button and End live in the composer. You can keep typing. The dots of the End pill are a live meter of the microphone, as in Hermes Desktop.
- *Settings cut down to what Hermes Desktop has.* The conversation mode (Normal or GPT-Live) follows the server's `voice.voice_chat_mode`. GPT-Live is always listed, with the reason when it is not available, a place to add its key, and a "Try" button. The reply voice is two clear choices (Hermes server or this phone), with pickers instead of fields to type model or voice names.
- An OpenAI key for voice can be added from the app; it is stored on the server like any other key.
- GPT-Live can keep going with the screen off when "Continue while the screen is locked" is on (issue #103).
- *The on-device recogniser is ready when you tap.* If you talk to this phone, a chat on screen loads the recogniser ahead of time (only when the device has memory to spare, battery saver is off and the conversation runs on the phone), so the first start no longer waits seconds. While it loads, the line shows that it hears you, and what you say is kept for the recogniser.
- *Warm-up:* with server voice on, Console lets Hermes get the voice ready in advance so the first spoken reply starts without dead air.

**Home**
- *A board of sized widgets that never scrolls.* Now, Chats, Bots, Rooms, Cron and Tasks, each in three sizes; a bigger size shows more of the same thing (a small Cron is the next run, a large one is every job in order, with failures visible). "Now" replaces "Up next": what needs you first, then what is running, else calm.
- *Plan limits say whose they are.* Each usage block names the provider it belongs to, with its logo and the plan only when the provider reports one; the account in use comes first.
- Edit mode shows how full the board is; when nothing more fits you shrink or remove a widget.
- The profile switcher is a round button with the profile's face, and the title reads "CONSOLE" by default.

**Profiles, bots and pets**
- *One identity per profile, everywhere.* A profile's face is its pet, else its image, else its configured face, in Home, Bots, profile cards, the switcher, the island, rooms, widgets and notifications. A silhouette keeps the colour its owner chose.
- *The app pet.* The floating pet is the app's own, separate from any profile's: choosing it changes nothing on the server. It floats on the screens the dock belongs to (not in chats, settings or forms), stands on the dock's edge or wherever you drop it, and is remembered per device. "Back to dock" is a free fall, like Hermes Desktop's pet. It also tells what waits elsewhere (approvals, questions, notices of other profiles) behind a badge. "Presence" in Pets is Off, Only in the chat, or Everywhere in the app.
- Skills, Tools and MCP servers are one row each, in creating and editing a profile, and open one list with a switch per item, grouped as the server groups them, with search past twelve entries.
- A bot's mascot can be picked from the Petdex catalogue, with search.

**Models**
- The fallback chain is edited like Desktop (add, change or remove one entry at a time) and is saved to the server.
- *"Remove provider" really removes it:* its keys (all of them), its account, or, for a provider that is connected through another program on the server, it is taken out of the model lists in Console and Desktop. Removed providers can be brought back from "Unconfigured providers".

**Notifications**
- *A running turn has its own live row* (a Live Update with a status-bar chip on Android 16), with the current step in plain words, the task progress, a timer and Stop. On the lock screen it never names a chat or a tool.
- Approvals and questions in ordinary chats can be answered from the notification (after unlocking), as bot chats already could.
- A reply shows its first line and can be answered or marked as read; a failed turn alerts.
- Scheduled jobs, tasks and goals arrive as plain rows that Android folds together, silent unless something failed, with "Mute" on the row.
- The connection notification is one calm line ("Connected to Hermes") that keeps its Stop action.
- Notification permission is asked for once there is a Hermes to hear from, never at launch and never while a connection screen is open.

**Home-screen widgets**
- A new family of launcher widgets: Now (with Allow / Deny), Quick chat, Cron, Bots, Rooms, Tasks and Chats. Each one resizes to show more of the same thing, up to eight rows. Widgets you had already placed turn into the new ones. Old data says since when instead of looking alive.

### Changed

- *Dock: a plain tap bar.* A tap goes where it says, in General and in Bot Mode (Home always opens Home). The dock can still be hidden by hand, and a visible handle above the system bar brings it back with one tap. The selected item is a filled icon in the accent colour, and a light glides behind the icons to the place you pick. It starts with Home, New chat, Chats, Bots and Tools; a dock you customised is kept. Creating something (a cron job, a task, a profile) is a "+" in the top bar, not a large button at the bottom.
- *A floating, translucent look.* Every page has floating header pieces like the chat, in one tone for everything that floats, across all themes. The title is one line, the page's name, as tall as its buttons; lists scroll under the header and dissolve before the dock. Menus, dialogs, selects and the three-dots button use the app's one floating surface. The Tasks board scrolls under the header, each column a list of its own.
- A bot chat runs its profile's model, from every way into it, and a plan being checked locks nothing. A profile's and a bot's model is chosen from a picker, never typed.
- No face next to each reply in one-to-one chats; rooms keep the speaker's face.
- The Profiles list is tidier, with "New profile" in the top bar.
- The connection check no longer questions a healthy connection when the Gateway does not serve a plugin: Hermes serves plugins from the Dashboard, so an optional capability that is absent no longer counts in the verdict.
- Voice settings no longer offer your own voice services (Kokoro, an OpenAI-compatible endpoint, ElevenLabs directly, a custom voice API, your own dictation server). Existing setups are moved to the matching server or phone voice so nothing stops working.
- Task lists end with their turn: a finished list lingers a moment and leaves; an unfinished one no longer comes back on the next turn, after reopening the chat, or on Home.
- Faster opening: Bot Mode opens instantly with what you last saw and refreshes in the background; a recent chat shows its conversation immediately while it refreshes.
- Swiping a sheet or a notice closed is one motion that follows the finger; a short pull eases back instead of snapping.

### Fixed

**Chat**
- A chat reopened under the id Hermes gave it (from a notification, a list or the pet) could refuse to send: the text came back into the composer with nothing on screen and nothing in the log. It sends what you typed now.
- A send that does not go says so: Console records why a send was refused (a code, never text or ids) and tells you what to do.
- A message could stay in the composer as a draft, never sent, after the same chat had been opened a second time. It is sent now.
- A turn the gateway refuses after you left the screen settles instead of staying "working", and a turn the Dashboard refuses says so, with the sign-in that fixes it.
- Sending a message and leaving right away no longer leaves a duplicate draft behind.
- A queued message that was never confirmed can be retired with "Stop waiting", without resending it and without blocking the rest of the queue. Already-accepted messages no longer offer actions that do nothing, and Send now and Delete tell you when they fail.
- New content no longer drags you to the end while you read further up, and the edge bounce is smooth.
- `/skills` opens the Capabilities hub and `/model <name>` now always responds.
- A reply dissolves behind the composer and its status pill, in chats and in rooms, instead of colliding with them.

**Voice**
- *More reliable dictation:* text is no longer dropped with engines that record first and transcribe after; speech said to the phone is no longer thrown away; backgrounding the app or leaving the chat keeps what you dictated; a double tap on the mic no longer starts two recordings. The dictation bars now follow your voice, also when you speak to a phone.
- The recogniser stays loaded between starts and says when it is not ready; one released while it loads frees its model; a speaker without echo cancellation is no longer reported as an error.
- *Automatic language (issue #65):* choosing "Automatic" for server dictation no longer causes errors with some providers, and settings saved by the previous version are repaired when you open dictation settings and save. Thanks to the user who reported it.
- *Read aloud:* keeps working after choosing the Hermes server voice, with no need to restart the app.
- *Real server errors:* when the server rejects a voice request you now see its reason instead of a generic message, and the voice card no longer says "ready" after a failed test.

**Bot Mode and rooms**
- Rooms load in parallel and only fetch what is new. Each room's status strip shows who is replying (with a timer) and who is next. In the conversation, the turn's status line appears right where the answer will land.
- "Needs you" only shows while something actually still needs you: opening a room clears mentions and failures you have already seen. Approvals keep asking until you answer them.
- Failure cards can always be dismissed, and Retry only appears when it can really be done.
- Reading older messages no longer moves the conversation; an "N new" button takes you back to the bottom.
- Sending in a long room is much faster, and an action in one room no longer wipes the state of the others.
- Each bot's notifications wear its own colour, the live card shows the state as clear text, and muting a room withdraws its live card.
- Approval buttons work again after answering, and read-only connections can change a room's notification level.
- Changing a bot's model no longer freezes its card.

**Launcher widgets**
- An update replaces what the launcher already shows instead of adding to it; a narrow card's answers always fit; a board's one sentence wraps and can say what to do; the Chats, Cron and Tasks widgets stay current with the lists Home already reads.
- The one widget that can carry an answer stays off the lock screen.

**Connection and stability**
- A turn recovered after a dropout no longer stays on "reconnecting" and "working" forever: it settles on its own, without duplicate bubbles, and the chat reconnects.
- Status no longer says "connected" or "agent online" when the Dashboard password or API key is rejected; it now says so in amber.
- The chat side menu reflects whether you are really connected.
- Restarting the gateway only confirms the restart once it is actually back.
- Switching instance takes you back to the start, so every tool points at the new one.
- Removing SSH access also closes any open terminal session.
- Tapping a notification while the app is open takes you to its content: chat approvals and results open their conversation, and room or bot notifications open once, without stacking a second copy of the screen.
- A hidden dock that could not be recovered on phones with gesture navigation is fixed.

**Everything else**
- Many texts that were stuck in Spanish or English now follow the app language: session titles, instance states, SSH and SFTP errors, gateway diagnostics, activity logs and voice notices.
- Screens under the floating dock no longer hide their last rows.
- Chats archived or hidden on the device also disappear from Home and the side menu.
- Cron explains the "All profiles" view instead of calling the instance read-only.
- The SOUL screen no longer claims it cannot be edited when it can.
- The status panel hides the repair button after a successful repair.
- In rooms, @mentions are only links when they lead somewhere, and bot names are consistent across the room.
- "Edit models" opens with every provider closed and hides individual models only.

### Removed

- *The Mobile Bridge, for new installs.* Console no longer installs, updates or talks to it; nothing is sent to `/bridge/*`. Everything it carried (skills, SOUL, memory, cron, Dashboard access) goes through the Gateway and Dashboard of Hermes itself. Existing bridge installs keep running on the computer until you remove them with the helper's one-line cleanup.
- The copies of the setup scripts in the app's repository (`scripts/hermes-*`): the setup helper has its own repository and the app only shows its commands.
- Support for running Hermes on the phone itself: its setup flow, its extra permission and its notices. Console connects to a Hermes that runs on a computer or server.
- The gesture dock with its coach, the swipe gestures and the automatic hiding, and the first-run welcome and four-page intro that came with them.
- Hiding a whole provider as a separate step (removing it is enough).
- The pet of Home, its walk, the "show on Home" and "moving pet" switches, and the old Mascot settings page.

### Known limits

- With the app closed, launcher widgets and the live notification show less detail and say since when their data is; background refresh needs "Listen in background" on.
- A question from Hermes can be answered from its notification, but a launcher widget only opens it.
- Pausing a GPT-Live session while Hermes works is not in this release.
- Attachments whose files no longer exist on the server show as "Not available"; files attached by a relative path are listed but not downloaded.
- Search inside a chat covers the loaded conversation and can page older messages; it does not search other chats.

## 1.2.14 (9420) — 2026-09-27

Reconnection and reliability fixes, a redesigned Bot Mode, one shared design
system, rich conversation notifications and Grok-style widgets, an
action-first subagent/session/task detail experience, and a single
Capabilities hub for skills, plugins, MCP servers and connectors. Physically
QA'd on a Pixel with the full stack installed.

### Reconnection, activity pill and chat
- Reconcile the OPEN conversation transcript — not just the session list — when
  Hermes signals `sessions.changed` from another surface (Desktop, CLI, another
  Console instance) on the same session: a message written elsewhere now
  appears in an already-open chat automatically, deferred while Console's own
  turn is streaming and applied once it settles, verified across reconnects
  and a provisional-to-durable session promotion, with no cross-profile
  leakage. Physically QA'd end to end on a Pixel against the real gateway.
- A turn whose completion was lost during a disconnect is recovered from
  server state instead of staying "running" forever; a pending approval is
  restored the same way.
- Network change / app resume probes the socket without ever killing a
  healthy one, and the close reason (heartbeat/probe timeout vs close/error)
  is logged without private data.
- Background processes and the subagent count stay visible as *last known
  state* across a lost transport until a fenced refresh, a newer durable
  completion, or a bounded max age settles them; old history pages and
  compaction clones never falsely settle retained work.
- Every persistent in-chat notice (Dashboard sign-in, truncated history,
  ownership conflict, refresh errors) can be closed with an accessible 48dp
  button; approval/progress dialogs stay non-dismissible on purpose.
- A queued turn whose acknowledgement was lost is removed once the durable
  transcript proves delivery, and the queue resumes automatically.
- Hermes updates launched from Console are tracked until the server proves
  completion. Fixes the abnormal WebSocket closures (#46) reported against
  1.2.13 with reconnect-storm backoff and clean close codes.

### Bot Mode redesign
- One roster screen for bots and rooms, with faces/avatars in a grid, a
  read-only Desktop room, and a "needs you" summary for pending approvals.
- Grok-style home-screen widgets: near-black card, state glow, large hero
  face, a room ticker and a Stop action; the original Hermes Console widgets
  are preserved unchanged for anyone who already placed them.
- Rich, groupable conversation notifications with a shared identity resolver
  (avatar → Desktop face → neutral glyph) across widgets, notifications and
  Live Updates.

### Design system, cron and connections
- One shared design system (dialogs, lists, content pages) replacing mixed
  boxed pills, ad-hoc modals and several model pickers.
- Human-readable cron schedules and a redesigned cron list/detail/builder.
- Reconnect-storm backoff and clean WebSocket close codes on every gateway
  connection.

### Subagents, sessions and tasks
- A flat activity row and a dedicated subagent detail page: live status,
  elapsed time, a working Stop/open action, a live tail while visible, a steer
  field and a public timeline.
- Session detail as one scrolling page with collapsed technical details and a
  full Kanban task detail page with the block reason inline.

### Single-scroll details and dialog sweep
- Skill, memory, bridge/gateway log and run detail pages are single-scroll;
  35 confirm/decide dialogs moved to the floating dialog system.
- *Settings › About* shows the install source (Google Play, GitHub/Obtainium
  or manual) with the matching update path and an uninstall-to-switch note.

### Capabilities
- A single *Capabilities* hub (Catalog / Installed / Connectors) replaces the
  separate Skills and Extensions entries, with install/update/enable/disable
  actions that call the real server and honest read-only/error states.

### Known limits
- If the device is disconnected for more than ~20s, Hermes reaps the live
  session even with work running; Console shows the last known state as
  stale and cannot confirm the work is still alive (upstream, not Console).
- Home-screen widgets redraw on update only; faces do not animate
  continuously (Android RemoteViews/Glance limit).
- Connecting accounts and adding MCP servers from the Capabilities hub are
  not yet available there; use *Advanced settings* meanwhile.

## 1.2.13 (9345) — 2026-09-25

Chat reliability, long-session performance and attachment fixes, aligned with
Hermes Desktop behavior. Physically tested on a Pixel 9 Pro (Android 17).

### Sending, retry and subagents
- Show the first turn of a new chat once: the provisional-to-durable session
  boundary no longer duplicates the user message or the reply.
- Retry a failed send only when durable history proves it was not delivered;
  ambiguous states keep the error and offer discard, so a retry can never send
  twice. The created session id is persisted, so this holds even if Android
  kills the app between the failure and the retry.
- Update the live subagent card to its final counts and duration in the first
  turn of a new chat; delegation metadata with ids only is hydrated from
  history. Historical subagent activity is one compact line.
- Do not count gateway processes reported as `exited` as background work in the
  session list (Desktop parity), and clear stale "working" rows after network
  loss.
- Repeat history hydration only after transient connection errors or timeouts,
  never on permanent server errors.
- Keep durable history usable while a session is compacting (Desktop parity);
  projection caches are byte-bounded and invalidated on profile or connection
  changes.
- Keep the Home composer draft across backgrounding and force-stop; delete it
  with the profile's data.

### Chat and long sessions
- Keep narrated assistant text visible across tool calls and interim segments.
- Prevent a retained historical assistant row from displaying the next external
  turn's live response a second time. Reset the visual turn identity without
  deduplicating text or discarding the historical answer.
- Keep durable in-flight corrections out of the real user-turn count, preserving
  edit targets and transcript reconciliation after refresh.
- Queue ordinary sends durably in FIFO order while a turn is running, without
  implicit steering or interrupting the parent or its children. Explicit
  "Steer now" and edit/rewind actions retain their existing behavior.
- Re-arm plain-text queues when a turn reaches its authoritative terminal state.
- Reduce repeated transcript projection and Markdown work in long chats, while
  preserving split-rendering equivalence and streaming frame-budget coverage.
- Keep the composer editable during transcript refresh and avoid invalidating
  the whole transcript during keyboard opening. Submission remains fenced until
  the interactive refresh publishes.
- Share only identical in-flight opening reads of the stored transcript;
  scrollback and recovery retain independent reads and authority checks.
- Settle interrupted subagents as cancelled after an explicit edit/rewind, rather
  than leaving old activity running or presenting cancellation as a failure.

### Attachments and previews
- Render `::preview{file="..."}` image/file directives through the authenticated
  media pipeline (#49). HTML previews are downloadable file cards, not live
  embedded Desktop widgets. Unknown directives remain visible as text.
- Preserve image thumbnails across transcript rebuilds, keep their aspect ratio,
  align composer attachments to the start, and remove misleading pending badges.

### Recovery and navigation
- Recover idle chats after the server reaps their runtime instead of remaining
  indefinitely on "Reconnecting…" (#46). This fixes a demonstrated recovery path,
  not every possible Android process crash or network failure.
- Let Kanban logs and other long text panes scroll under a vertical drag (#48).
- Allow Home or Bots to be selected as the initial screen, without overriding
  notification or deep-link navigation (#47).
- Add regression coverage for composer drafts across navigation and Bot Chat
  (#37), and for speech-engine recycling between recordings (#39).

## 1.2.12 (9320) — 2026-09-23

Reliability and long-session release. Hermes kept working when Console was
closed, stopped or lost its connection; what failed was what Console showed
and what its controls did afterwards. This version follows Hermes Desktop's own
behaviour for Stop, editing, queueing and reconnecting instead of a bespoke
one, and it was checked on a real Android device and emulator against a live
Hermes backend.

### Stop, edit and queue (Desktop parity)
- Stop always reaches the server, like Desktop: it is no longer blocked by a
  local ownership check or by a failed disk write, it settles from the
  gateway's real terminal signal, and it escalates within a bounded eight
  seconds instead of hanging on "Stopping…".
- Stop is available whenever Hermes is busy for any reason — a running turn, a
  background process, a subagent, a loop or work started elsewhere — from the
  chat composer and from the working rows on Home and in the list. It also
  stops the background processes, refreshes their state right away, and a
  stopped turn now says "Stopped" instead of "Completed". A session that was
  left running from an earlier auto-continue shows a one-tap "Stop this
  session" banner.
- Sending right after Stop interrupts first (Desktop's three-second window).
- Editing a message resolves the row by content like Desktop, sends the row
  ids the gateway needs so consecutive edits work, restores the transcript
  cleanly if an edit fails, and never leaves an orphan bubble.
- Queue and "force": a redirect the backend declines because the turn had just
  finished is no longer reported as a failure — the message simply stays
  queued, like Desktop; drained messages are flagged as queued; "Steer now" is
  hidden where the connection cannot steer.

### Reconnecting and network loss
- After losing the network mid-turn the chat now recovers on its own: retries
  back off with full jitter up to fifteen seconds, wake up as soon as Android
  reports the network is back or the app returns to the foreground, mint a
  fresh gateway ticket on every attempt, treat only a confirmed sign-in
  failure as final, and adopt the finished answer from the stored transcript
  when the turn ended while the app was offline. While the connection is down
  the chat says so calmly instead of claiming the model is thinking, and
  announces "Reconnected" once.
- The conversation lists refresh from gateway events with one slow safety
  poll, and the chat's own background polls are event-driven with adaptive
  backstops, like Desktop. Reconnect backoff only resets after a stable
  connection and replayed events are not applied twice.
- Approvals, clarifying questions, sudo and secret prompts work again: Console
  now tells the gateway it can answer server requests (#42).

### Chat
- One assistant bubble per turn, with a single floating activity pill above
  the composer for whatever is live (current action, task progress, a timer)
  that expands in place into a compact, scrollable live panel: tasks with
  animated checks (a finished task keeps its check on screen for a moment
  instead of vanishing instantly), the current step, a "Done" list with
  durations, and background work, subagents and loops each keeping their own
  controls. The bubble itself keeps only a muted line under the assistant
  name, worded and timed like Hermes Desktop's "Thought for 40s" / "Thought
  briefly" / "Thought" ("Pensó durante 40s" / "Pensó un momento" / "Pensó" in
  Spanish; the measured time while you watch it live, no time once reopened),
  expandable to the same detail;
  internal bridge-only steps (tool routing plumbing) are never shown, and a
  reply that only reasoned or only ran bridge steps no longer leaves an empty
  second bubble.
- The assistant header shows the companion avatar plain, without a loading
  ring, next to its name in the theme's accent colour; the line under the name
  is that turn's collapsed status, not the model name (already shown at the
  top of the chat).
- Editing your own message happens in the bubble itself — tap the pencil and
  the text becomes an editable field in place, no modal sheet — and the field
  now opens with room for several lines from the start instead of a single
  cramped line.
- Compacting a conversation, automatic or manual, shows one small floating
  pill above the composer (never overlapping the composer, the turn's own
  activity pill or the last message): a ring, "Compactando", the real facts the
  backend reports (message/token counts) and a real timer — never an invented
  percentage, since the backend does not report compaction progress. When it
  finishes the same pill turns into "Compactado · 38 → 34 mensajes" (or
  "Nada que compactar · N mensajes" when the server had nothing to do) and
  fades. Like Hermes Desktop it is driven by the server's own events while the
  app is alive, and the composer is locked only during that live compaction.
- If the app is closed or loses its connection while Hermes is compacting,
  Console never guesses and never locks you out: when you reopen the chat it
  reads what the gateway recorded while you were away and shows the pill again
  (with the real elapsed time) only if the server is still compressing, then a
  single "Compactado" result; if it cannot tell, it shows nothing and leaves the
  composer free. Sending while the server is compacting keeps your text and
  says Hermes is busy.
- A conversation whose session no longer exists on the server opens as a
  fresh chat with a small notice instead of a red error card, and a compacted
  transcript shows the server's own display text instead of the internal
  "prior context" marker. An edit whose target was compressed away is no longer
  retried pointlessly. The slash-command palette closes when the drawer opens or
  the composer loses focus instead of floating over the drawer.
- In the conversation lists (Conversaciones and Inicio) the status line under
  a chat's title now has its own colour and weight instead of the title's:
  green for "working / using tools", a calm secondary tone for compacting,
  amber when it needs you, red for a failure and muted when idle — all meeting
  WCAG AA contrast on every theme.
- Stop's confirmation is a small, discreet single line above the composer that
  clears itself a few seconds after a clean stop and disappears the moment a
  new turn starts; it only stays on screen while something still needs your
  attention (a retry, background work that would not confirm as stopped).
- Stop now also reaches active subagents, not only the foreground turn and
  background processes, and it only reports success once the roster actually
  confirms nothing is left running; if something could not be confirmed
  stopped it says so instead of claiming otherwise. Stopping one session can
  no longer affect another session's background processes on a shared
  connection.
- The "scroll up" arrow only appears when there is a real signal that more
  history remains to load, never as a generic "scroll to the top of what's
  already loaded" shortcut based on scroll position; the "scroll to bottom"
  arrow only appears when the conversation actually overflows the screen,
  live or after reopening a chat — a short conversation that fits no longer
  shows a spurious arrow either way.
- The text file viewer can actually be scrolled: a text-selection widget was
  claiming every vertical drag before it reached the scroll view.
- The compact context-usage chip never shows cumulative session tokens where
  the occupancy percentage belongs; when the context window size isn't known
  yet it shows a neutral placeholder, and the same rounding is used everywhere
  a token count is shown so it can't disagree with itself near a
  thousand/million boundary. Its accessible label is restored for screen
  readers.
- Files and media Hermes delivers (`MEDIA:`) load by themselves and open in
  in-app viewers: images (zoom), video, PDF (first-page preview and page
  viewer rendered natively on Android), text files (inline preview and a
  selectable viewer), audio, plus Save and Share. Only paths Hermes announces
  are fetched, the server stays the authority, large files ask for a tap and
  previews are cached on disk.
- Background work stays visible: running subagents and processes, watch
  patterns and hits, loops, heartbeats and goals show as one compact pill in
  the chat and as a "Background · N" chip on Home and in the list, and clear
  only when the backend confirms they are gone. Home and the list keep showing
  what Hermes is working on after the app was closed completely.
- Reopening the app mid-turn no longer duplicates your message or sticks on
  "Connecting"; a turn Hermes starts by itself appears as its own message and
  no longer overwrites the previous one.
- Transient messages float at the top in one calm style (no coloured side
  bar) and never cover the composer; the floating activity pills reserve their
  own space; the "scroll up" arrow appears only when it has something to
  reach; internal rows (personality switch, auto-continue, process completion)
  no longer appear as your messages; conversation previews show readable text
  instead of raw tool-call JSON.
- Silence no longer fails a turn: a long foreground tool no longer produces a
  false "Modelo sin respuesta" (a hint appears after five minutes).

### Security
- The generated-file/`MEDIA:` denylist that keeps Console from ever fetching
  or rendering a sensitive path is substantially wider (SSH keys and
  `.ssh`/`.gnupg`/`.aws`/`.kube`/`.docker`/`.azure`/`.gcloud` directories,
  `.netrc`, shell history files, more certificate/key extensions, `/proc`,
  `/sys`, `/dev`), with a second check right before a text file is ever shown
  inline. Installer/executable files (`.apk`, `.exe`, `.msi`, `.dmg`, `.sh`)
  can no longer auto-load, preview, or be opened through the external-open
  path. This is defense in depth on the client for gateway configurations that
  do not confine file access to a workspace folder.
- Downloading an attachment can no longer be redirected to another host with
  Console's session credentials attached; an incoming share from another app
  is only accepted from a `content://` source, never a raw file path.
- A concurrent download of two attachments failing to authenticate could,
  under a burst, retry without bound; a single failed authentication now
  always resolves within one retry.
- The public release-evidence package no longer includes the maintainer-only
  build manifest, which carried this machine's local toolchain paths; the
  packaging gate now also scans every shipped file for a personal path or
  private IP before release.

### Fixes from GitHub issues
- #42 approval and prompt requests were withdrawn by the gateway (see above).
- #39 voice transcription became unreliable from the second recording: the
  speech socket is now closed cleanly before the next recording starts.
- #37 the composer draft: covered by regression tests for normal, new, Bot
  Chat and room conversations, restarts and quick exits; drafts are shown on
  the list row.

### Correctness and performance
- An edit that got interrupted mid-flight by a Stop or by another turn
  starting could truncate the visible transcript while quietly reporting the
  edit as sent; it now rolls back and shows the failure like any other failed
  edit.
- A short local network failure while checking for older history no longer
  permanently pins "more history available"; it now retries transparently.
- The activity panel no longer recomputes on every keystroke, scroll frame or
  unrelated screen update — the guard that was meant to skip that work now
  actually does.
- Four new interface strings that shipped in English by mistake are now in
  Spanish; a few other small text and one-off state inconsistencies around
  Stop and the compaction indicator are fixed.

### Other
- The GitHub-release (`full`) app icon now has the same cream launcher
  background as the QA/Play builds; it previously inherited an unrelated dark
  background because that flavor never had its own icon override.
- Long history stays reachable after a compaction and the local transcript
  cache keeps the newest 1,000 messages (2 MiB), telling you when it is
  truncated.
- Sharing a link to Console pastes only the link; an empty shared session no
  longer fails. Bot Chat resumes its stored conversation and the "no companion"
  choice persists.
- The app now declares the normal `ACCESS_NETWORK_STATE` permission so it can
  reconnect the moment Android reports the network is back.

### Known limits
- Notifications for work finishing on another device (for example a tablet)
  are not included: Hermes routes those events only to the surface that owns
  the session.
- The gateway does not yet give exactly-once certainty when the connection
  drops while a message is being submitted, and a turn that produces no
  activity for ten minutes while detached can be interrupted by the server.
- Console and Hermes Desktop still cannot continue the same live turn across
  clients (cross-process lease on the server), and force-stopping the app from
  Android settings stops all delivery until it is opened again.

## 1.2.11 (9009) — 2026-09-19

- Bot Mode reaches parity with Hermes Desktop's bundled plugin, using only the
  server APIs that exist today: bot sections (create, rename, delete, file a
  bot, undo), create a bot from a clone, a fresh profile or an empty one with
  skills, toolsets, MCP servers, model and SOUL, create on another saved
  connection, an advanced editor for existing bots, full duplicate (memory
  and look included), geometric and blob faces, AI-generated avatars, a
  cross-connection roster with a bounded offline cache, `[bot:<name>]`
  attribution on routines, and native rooms that span machines through
  RoomLink. What Desktop keeps in local plugin storage (empty-section order,
  room pin/order, courier DMs, warm backends) has no server equivalent and is
  documented as such rather than faked.
- `@mention` handoff between bots, with an autocomplete palette that resolves
  friendly names and aliases, plus room recipients, per-member presence and a
  compact room summary pill.
- Bot and chat history now loads over the already-authenticated gateway
  WebSocket (`session.history`), the same channel Desktop uses, instead of the
  per-profile REST key. Profiles without their own `API_SERVER_KEY` no longer
  show "Could not load messages" (HTTP 401). REST stays as the fallback.
- Shared rooms: `groups.send` is enabled again, the room driver is re-checked
  instead of caching a negative answer while the server worker starts, the open
  room refreshes on its own, `@all` and `@everyone` are offered by the
  autocomplete, and send/refresh failures are shown inside the room.
- A dropped socket no longer hides a finished reply. Console reads the durable
  transcript first and only falls back to reconnecting, and it stops polling
  the whole conversation while you are typing a draft. Thanks to
  @josephsellers for #38 and #40, including the field-tested analysis behind
  them.
- Dock v2 (per-profile items, contextual Back, style customization) extended to
  Cron, Tasks and Tools; drawer grouped into header, navigation and footer
  zones; Tasks gets a List/Board toggle; flatter floating Cron, subagent and
  preview surfaces; Bot Chat is writable like any other chat; per-item
  notification mute for cron jobs and Kanban tasks; 44 dp minimum tap targets
  on two dismiss/refresh buttons.
- About 50 previously hard-coded strings (chat, memory, bridge, SSH/SFTP,
  mascots, local install, Ollama, Skills) now live in the English and Spanish
  resources.
- Screen changes no longer fade the whole page in; the slide and parallax stay,
  and the per-frame full-screen offscreen layer is gone.
- Rendered automatic standing-goal continuations as compact resumed-turn
  events when reopening an active Desktop session, including legacy history
  persisted before display metadata was available.
- Standing goals (`/goal`) now show live in the composer: a compact one-line
  status (turn count, paused/waiting/blocked/done) sourced from the
  structured `session.control` contract, not text scraping. Tapping it opens
  the full contract, criteria and quality gates, with pause/resume/resume-now
  and clear actions. A state transition (not each intermediate turn) notifies
  through a new `local_agent` source, with its own settings toggle. Scope
  note: this is observed live while the session's socket stays connected —
  there is no background poll for a fully closed app, since
  `session.control.read` is a control-channel RPC, not a REST endpoint the
  background service can poll the way it does Cron/Kanban.
- Notified when a session being driven from another surface (Desktop, another
  Console, TUI) reaches a proven terminal state (completed, failed or
  interrupted) while this device is connected, reusing the existing
  cross-surface activity projection and the Runs notification channel. The
  notification never names the originating surface or session content — the
  projection is deliberately blind to that identity.
- Surfaced the result of a background task started from the Agent Center
  (`prompt.background` / `background.complete`) as a single-line strip above
  the composer, tap to read the full text, plus a notification when the app
  is backgrounded but the process is still alive. The system notification
  never repeats the task's own output, only its outcome. This only works
  while the app's process stays alive (foreground, or background before
  Android reaps it) — there is no gateway endpoint yet to reconstruct a
  background task's outcome after a cold start; closing that gap needs either
  a new poll endpoint or the shared gateway.
- Raised the default JSON-RPC request timeout from 30 s to 120 s across the
  gateway client's general-purpose request paths, so a slow mobile connection
  no longer times out calls that a desktop connection would complete
  comfortably. Call sites that already pin their own explicit timeout are
  unaffected.
- Fixed the on-screen keyboard closing unexpectedly while typing in the chat
  composer. The attachment preview strip and the text-field row had no
  `Key`, so attaching a file (or a session compression starting) while
  typing changed the number of children ahead of the row and Flutter
  reconciled by position, remounting the row — and its `EditableText` — even
  though the same `FocusNode` stayed logically focused. Both now have stable
  keys.

## 1.2.10 (9008) — 2026-09-14

- "Reintentar" on a failed turn always does something: it first reconciles
  with the durable transcript and, when the server has no evidence of the
  turn, resends the prompt instead of ending silently. The error bubble's own
  prompt is used when the screen no longer remembers the last one (relaunch).
- Redesigned the blocking prompt card (clarify, sudo, secret): it now rises as
  a compact sheet above the composer over the dimmed transcript instead of
  replacing the whole screen. Choices are full-width option rows with a
  selection indicator and a "Recommended" tag parsed from the agent's label;
  free-text answers use an inline field; the question list scrolls under the
  keyboard instead of overflowing.
- Fixed the false "Modelo sin respuesta" (`firstTokenTimeout`) while the agent
  waits on a human: liveness events (`status.update`, `tool.*`,
  `session.info`) no longer restart the 90 s inactivity watchdog under a
  pending approval, clarify, sudo or vault card. The budget resumes once the
  card is answered or withdrawn.
- Speak the Hermes Agent v7 prompt contract: `approval`, `clarify`, `sudo`,
  `secret` and `terminal.read` now arrive as JSON-RPC server→client requests
  and are answered on the same socket with the request id. Batch clarify
  answers lock through `clarify.lock`, `request.cancel` withdraws the card,
  and `open_requests` returned by `session.resume` / `session.events.since`
  re-deliver questions that were waiting across a reconnect. A backend that
  still emits the legacy `*.request` events keeps working unchanged.
- A socket drop mid-turn against a gateway without `turn_idempotency_v1` (the
  official one) now resumes the live session and adopts its inflight turn
  instead of failing the turn immediately; the turn only degrades to a
  recoverable failure when the server has no evidence of it.
- Added a global, privacy-bounded activity projection to the session list for
  work started from Desktop or another Console. It reconciles active-session
  and process lists, blocking prompts, reconnects and replay uncertainty without
  persisting free-form event payloads or acquiring session ownership.
- Fixed consecutive turns in one Desktop runtime disappearing after a terminal
  event while preserving ordered Stop evidence against genuinely older roster
  responses. Unknown runtimes, session-library changes and pull-to-refresh now
  trigger bounded authoritative reconciliation.
- Activity reconnect now uses capped backoff and an age ceiling: stale state is
  presented neutrally and stops claiming current liveness. Session/profile
  deletion purges the encrypted public journal and lifecycle pauses flush it.
- Kept ordinary input and edits on the established next-turn FIFO path; this
  activity display does not add redirect/steer, invent background process
  events, or claim that queued work is already running.
- Made the Spanish activity pill fit at 200% text scale and expose one merged
  accessibility label rather than duplicate row live-region announcements.
- Approval actions now follow Desktop's exact `choices`, `allow_session` and
  `allow_permanent` capabilities in both UI and automatic policy paths.
- Vault unlock, login-save and code requests remain visibly blocked with a safe
  Desktop-continuation card; Console stores none of their secret payload.
- Rewrites restore their optimistic transcript rollback whenever submission is
  not accepted. Queued composer turns are encrypted before clearing, restore in
  FIFO order, retain rejected heads with bounded retry and expose manual retry.
- A matching `session.reclaimed` event invalidates only its exact owned binding
  and performs a cold reattach. Steering automation, `background.complete` and
  `missing_servers` handling remain deferred to 1.2.11.

- Captured structured `video_generate` results from live Gateway events and
  durable REST history even when the final assistant prose does not repeat a
  `MEDIA:` directive. Media cache identity and managed-file downloads are now
  scoped to the active connection and profile.
- Rendered generated images and videos inline from Hermes `MEDIA:` responses.
  Media stays behind an explicit load action, downloads through authenticated
  bounded streams into app-private cache, validates the file signature and
  never exposes server paths or signed URLs through chat, copy, speech, link
  previews or notifications.
- Mirrored turns started from Desktop, TUI or another Console while they are
  running, without acquiring session authority or leaving a permanent loader.
  Durable refresh replaces only the matching live projection and preserves
  legitimate repeated prompts and replies.
- Replaced the quadratic JSON-number parser that could block Android's UI thread
  on large numeric Gateway frames with a grammar-preserving linear scanner.
- Preserved newest-first chronology when compacted terminal projections and
  newer durable turns meet during pagination or refresh, including multiple
  compacted groups whose old identities disappear in the same pass.

- Loaded retained compacted display history through Hermes' existing passive
  Dashboard API (`include_compacted=true`), accepting both current `messages`
  and legacy `data` response shapes without merging them. Older servers or
  rotated lineages that cannot prove full coverage remain explicitly partial.
- Kept confirmed conversation history visible while refreshing, reconnecting or
  reopening chats, without reloading a duplicate transcript.
- Kept an active subagent card mounted when a new human turn is inserted; late
  completion updates the same stable row once. The card shows only authoritative
  status, model, duration and aggregate counts, and labels unavailable historical
  detail instead of inventing an identity, goal, activity or result.
- Made WebSocket reconnect replay sequence-aware: ordered replay, live-frame
  fencing, epoch isolation and fail-closed recovery when replay is truncated.
- Kept malformed replay sequence values from corrupting the monotonic watermark.
- Queued ordinary Chat and Voice input received during an active turn for the
  next FIFO turn; these surfaces no longer call `session.redirect` or
  `session.steer`, and remote queued turns do not fall back to REST.
- Improved durable recovery of queued turns and safe persisted subagent
  completion projection.
- Kept session listing, opening, hydration and pagination passive. Ownership
  conflicts during explicit mutations fail closed without automatic resume,
  retry or takeover.
- Added native `/compress` progress/results and preserved safe persisted
  subagent history as editorial cards. Public completion events can settle a
  card without implying current cross-process liveness or exposing internal
  transport markers in chat or lists.
- Separated Cron, Kanban and safe persisted subagent history from user chats;
  Cron delivery failures remain visible while no-op runs and completed Kanban
  items stay quiet.
- Preserved conversations already observed by Console when the legacy Gateway
  returns a later bounded list that omits them, without retaining rows that are
  explicitly archived or outside the active filter.
- Kept API-originated conversations — including Console chats — in «Chats»;
  `api_server` is a transport and is no longer treated as an automation source.

## 1.2.9 (4964)

- Replaced raw Desktop session-owner rejections with private, actionable UI,
  preserved the server's structured rejection reason and made safe retries
  replace the failed local turn instead of duplicating it.
- Fixed chat history disappearing, reordering or losing visible content during
  overlapping refreshes, pagination, reconnection and Desktop snapshot
  recovery.
- Restored the final assistant reply automatically after reopening a chat that
  was backgrounded or closed while tools such as web search were still running.
- Unified the exact Desktop and Console message identities used by refresh,
  backfill and Stop, so cancelled replies stay cancelled without hiding or
  reviving legitimate responses.
- Preserved partial transcripts conservatively until the server proves they are
  complete, including long conversations and compacted histories.
- Improved WebSocket heartbeat recovery after Android suspends the app, avoiding
  false Gateway disconnects when returning from the background.
- Added optional persistent background listening that remains active until the
  user turns it off and can privately notify about replies, runs, Cron and
  Kanban transitions.
- Hardened notification deduplication and cross-isolate persistence across app
  restarts, package updates and process death.
- Kept Voice, dictation, read-aloud, SSH and SFTP foreground ownership isolated
  from the persistent Android 15+ messaging listener.
- Expanded deterministic coverage for transcript identity, pagination races,
  Stop tombstones, Desktop recovery, subagents, Gateway suspension and
  background automation.

## 1.2.8 (4943)

- Improved chat recovery across network loss, backgrounding and reopening,
  including duplicate protection, safer rewind boundaries and stronger
  profile/session isolation.
- Added complete Hermes Desktop `clarify` handling for single and batch
  questions, including restored pending prompts, sequential acknowledgements,
  partial retries, authoritative-answer fencing and fail-closed replay
  reconciliation.
- Kept completed-reply notifications private and routed to the exact session
  while the app process remains available in the background. Durable
  closed-app notifications for runs, Cron, Kanban and approvals remain deferred.
- Preserved queued and interrupted turns durably across reconnects without
  resending prompts, duplicating messages or crossing profiles.
- Ordered conversations by canonical activity, added reliable relative times
  and made the composer support natural multiline prompts while keeping an
  explicit send action.
- Improved slash commands, dictation focus, compressed-task transcript hiding
  and chat controls aligned with Hermes Desktop.
- Refined Bots, Kanban and active-task clarity, plus voice lifecycle,
  interruption and waveform behavior on mobile.
- Hardened pairing, Windows onboarding, external providers and authentication
  fallbacks without rotating existing dashboard credentials.
- Made connection diagnostics honor authenticated `skills_toggle` and
  `plugins_api` capabilities using read-only, same-origin probes, with credit to
  Austin Law for the original contribution.
- Refreshed deterministic tests and Android/Flutter CI alignment. Final SBOMs
  and third-party license evidence are regenerated from the exact release tree.

## 1.2.7 (915)

- Added the Bots workspace with profiles, rooms, mentions and task-focused
  collaboration adapted from Hermes Desktop contracts.
- Added native companion rendering and configurable Blobatar bot identities.
- Added structured generated-image and artifact viewing without changing the
  approved textual chat streaming path.
- Improved Android back navigation between regular conversations and Bots.
- Redesigned voice and dictation settings so the active on-device/server route
  is explicit.
- Aligned Voice with the Hermes Desktop streaming contract, including
  `speak-stream`, single-response fallback, interruption acknowledgement and
  cleanup behavior.
- Improved typography, floating menus and transient notifications across small
  Android screens.
- Raised the Android target SDK to 36 and addressed current Play requirements.
- Prepared the project for publication under GPL-3.0-only with a fresh public
  history and preserved upstream notices.

Final signed artifacts are published only after the emulator/Desktop E2E matrix
and the release gate in [the distribution guide](docs/RELEASE_DISTRIBUTION.md).

## 1.2.6 (913)

- Previous Google Play baseline.

Earlier development history predates the fresh public repository. GitHub
Releases remain the authoritative source for future public release notes and
artifact checksums.
