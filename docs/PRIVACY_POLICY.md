# Privacy Policy — Hermes Console

**Last updated:** 2026-11-26

**Status:** draft for the next release. The owner has not approved it and it
has not been published to the public pages.

**Release scope:** `1.5.0 (14050)`, not released yet. This file is the canonical policy for the
current source. The deployed Spanish and English pages must match this revision
and identify the same date; a responding URL alone is not release evidence.

Hermes Console (the app is called Console on your device) is a client app that
connects to a Hermes Agent server that **you host and control**. This policy
explains exactly what the app accesses and why.
Public pages are hosted in
[Spanish](https://hermes.xpetalab.dev/privacy) and
[English](https://hermes.xpetalab.dev/en/privacy).

## The short version

- **The developer does not collect or receive your personal data.**
- **No developer-operated analytics, advertising, accounts, or tracking.**
- Your conversations and attachments travel to the server **you configure**.
  Optional voice and catalog features can contact the providers described below.
  They never pass through developer-operated servers — we don't operate any.
- Credentials (Dashboard username and password or session token, SSH
  credentials, API tokens) are stored **encrypted on your device** (Android
  Keystore / secure storage) and leave it only to authenticate with the
  server or optional provider you choose.

## Data the app accesses on your device

| Capability | When | Purpose | Leaves the device? |
|---|---|---|---|
| Microphone | When you start dictation or voice conversation mode. Continuing a conversation outside the app is a separate choice and is off by default | Convert speech to text or continue a voice conversation you started | Processing depends on the speech engine you choose: on this device, by Android's speech provider, or by the speech server you configure. Background capture always has a persistent notification with controls |
| Camera | Only while scanning a QR or taking a chat attachment | Read a connection QR, or capture a photo you choose to send | QR frames and decoded content stay on-device in the open-source ZXing scanner. A captured attachment is sent to your configured server when you send it |
| Photos and documents | Only after you choose an attachment | Add selected content to a conversation | Sent to your configured server when you send the message |
| Notifications | App-generated, local | Show agent events, including message text when «Hide notification details» is off, and controls for voice or Read Aloud you explicitly keep active | No |
| Local storage / Keystore | Always | Store your connection settings and encrypted credentials | No |
| Network (internet/LAN) | When you connect or use an optional online feature | Talk to the Dashboard of your Hermes server (or, with Gateway SSH, to its gateway) and fetch optional catalog/model content | See “Optional external services” below |

## Data we collect

**The developer receives none.** XPeta Lab operates no app backend and receives
no conversations, files, credentials, telemetry, or crash reports. There is no
Hermes Console account or advertising identifier.

## Optional external services

The app does not sell data and the developer never receives it. If you explicitly
enable or use one of these features, data is sent directly to the relevant
service under that provider's terms:

- Your messages, transcribed speech and attachments go to the self-hosted
  Hermes instance you select. Hermes is a third-party AI integration from the
  app's perspective and may itself send conversation content to the model,
  tool or search providers configured by that server's operator. Hermes Console
  cannot select or inspect those server-side providers. Review the privacy
  terms and configuration of your instance before connecting.
- Voice served by your Hermes: when you choose the Hermes server for speech, the
  text to be spoken or the audio to be transcribed goes to your server, which
  uses the speech providers configured there. Console no longer sends speech
  to speech services of its own.
- GPT-Live voice (off by default, available only when your server enables it):
  the phone starts a real-time audio session with the voice provider your server
  uses, through a session your Hermes server creates, and audio then flows
  between the phone and that provider under the provider's terms. The provider
  key stays on your server.
- Android system speech recognition: microphone audio; depending on your device,
  Android may process it through its configured online speech provider.
- Skills catalog search: the search phrase goes to your configured Hermes
  server, which looks it up in the skill sources it is set up with (skills.sh,
  GitHub and others) under their terms. Console does not contact those
  sources itself.
- Rich embeds in chat (YouTube, Vimeo, Spotify, X, Instagram, TikTok,
  Pinterest, maps): off for every type by default. If you turn a type on, or
  allow one when asked, opening that embed loads a page from the service in a
  sandboxed web view, so that service sees your IP address and browser. The
  choice is stored on the device only.
- Integrated browser (Workspace, and web links you tap in a chat): when you
  open a page, type an address or let the agent show you one, the web view
  loads that page directly from the site's own server, so that site (and its
  own third-party content) sees your IP address and browser, and may store
  cookies or site data in the app's web view, exactly as in any browser. It
  only loads `http` and `https` addresses, adds no channel that lets a page
  call into the app, and Console keeps no browsing history of its own and sends
  none to XPeta Lab. If the agent in your chat asks to read a page it opened,
  the text of that page goes to your Hermes server as the result of that tool
  call. Opening a page in the system browser instead hands only its address to
  the browser you have installed.
- SSH and SFTP: if you add an SSH host, Console connects directly to the host
  you enter; the host, user and credentials you save stay on the device.
- Gateway SSH (a connection type you choose): Console signs in to that SSH
  host, asks Hermes there for one-use tickets and sends your chat and
  requests to the Hermes gateway inside the SSH connection. It works only while
  the app is in the foreground.
- HTML cards created by your agent run automatically in replies. To require a
  tap first, turn off **Show cards automatically** in Settings › Chat.
  Attached HTML files still require a tap. Pages can contact other sites,
  which may see your IP address and any data the page transmits, including
  text you enter. Tapping anywhere on a card can also let it send text
  directly to your chat and its configured model provider. Supported
  gateways can keep that turn in the conversation history without a visible
  user bubble.
  Opening HTML full screen uses weaker network blocking. A link tapped
  there opens in your browser only after you confirm its address.
- Agents (Console Agents, optional): what you send to those agents goes to
  your server. Your Dashboard sign-in and the one-use ticket obtained with it
  go to the Dashboard you added; to an agents address instead if you type one
  under Advanced; or, without the Dashboard plugin, to port 9131 of an `http`
  Dashboard reached over Tailscale. «Activate» sends your Dashboard the address
  and commit of the plugin you confirm, and your server downloads it from
  there. The agents run on your server and may send content to the providers
  they are configured with there.
- Signing in with your account: if your Dashboard uses an account sign-in,
  Console opens the system browser on the sign-in page and stores the resulting
  token only in secure storage.
- QR scanning (for a pairing code made by an older setup helper) uses the
  open-source ZXing library and runs entirely on-device.
  Camera frames, QR contents, decoded results and scanner metrics are not sent
  to XPeta Lab, Google or any other service.

- Notifications are raised on the device. With the app closed they come
  over your own connection to your server from: the opt-in background
  listening (off by default; the only one that keeps watching Cron, Kanban and
  rooms); the turn service (on by default, switchable in Settings >
  Notifications; up to 30 minutes while a turn you started is running); and a
  bounded check (up to 10 minutes) that announces when that turn finishes. The
  last two need no opt-in and do not run under App Lock. Console uses no Firebase, push relay or other third-party service
  for notifications. A Gateway SSH connection has no background updates.
  With «Hide notification details» off, a notification can carry the text of a
  reply (up to about 1,000 characters). Code and common keys, tokens and
  passwords are left out on a best-effort basis. The lock screen version is
  meant to show only who and the state; Android's own lock-screen setting
  decides whether the full notification is shown there.

Petdex assets and optional speech/AI models are downloaded from Petdex,
Hugging Face, or GitHub. These downloads do not contain conversation content,
attachments, or credentials.
In «Connectors», a Nous managed app without a bundled mark shows its vendor's
public logo, read from `logos.composio.dev` (as Hermes Desktop does). That
request carries only the app's public name; that service sees your device's IP
address. It carries no cookies, credentials, conversation content or account
data.

## Security

- Credentials are stored using the Android Keystore / encrypted secure storage.
- HTTPS is supported and recommended for remote connections; the app warns when
  a connection is not encrypted.
- The app does not back up its data to cloud backup services.
- Camera capture only runs after a user action and never in the background.
- Microphone capture only starts from an explicit user action. Continuing a
  conversation after leaving the app is off by default and requires an
  affirmative choice. Android shows a persistent notification from which you
  can pause, continue, open, or end voice. Voice conversations and playback are
  never restored after reboot or process death and audio never starts from boot
  or a background receiver.
- If “Interrupt by speaking” is also enabled, that active voice conversation may
  keep listening while Hermes speaks so the user can interrupt or end it. This
  only runs on an echo-safe audio route and stops with the conversation, its
  notification controls, App Lock, or removal of the background opt-in.

## Retention and deletion

XPeta Lab does not receive or retain app data. Connection settings, drafts,
queued-turn recovery state, privacy-minimized notification delivery state,
downloaded voice models and credentials remain on your device until you remove
them in the app, clear the app's Android storage, or uninstall it. Notification
delivery state contains technical identifiers, statuses and cursors, not chat
text, notification previews or credentials. To recognise replies to messages
sent from this phone, the app also stores digests of technical identifiers,
never the message. Your choices of what a chat shows stay on the device too.
Credentials are stored in Android
Keystore-backed secure storage.

Conversations and attachments stored by the Hermes server follow the retention
settings of the server you configured. Where supported, deleting a conversation
in Hermes Console sends that deletion request to your server. You can also
manage or delete server data directly as its operator. Data sent to optional
Android, speech, TTS, model or tool providers is governed by those providers'
retention policies. Hermes Console does not create a developer-operated account.

## Children

The app is not directed at children. XPeta Lab does not knowingly collect
personal data from children or any other user.

## Changes

Updates to this policy will be posted at the URL above with a new date.

## Contact

Questions about privacy: **hola@xpetalab.dev**
