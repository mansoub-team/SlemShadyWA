# AskChats design

A native Mac app that keeps a local copy of every WhatsApp number a business uses, brings each one up to date, and lets the owner's AI agent answer questions about the chats: what is new, who paid, who is a new customer, what was agreed.

## Who it is for

Small businesses that run several WhatsApp numbers (sales, coaching, support). Numbers get blocked, lost or replaced; the chats must stay. The owner asks an agent such as Claude Code or Codex in plain language and gets answers and files from all numbers at once. The first user has a Mac and uses Chrome.

## Rules that may not be broken

1. **No backup without a yes.** Every number has a mode (`SyncMode`): `ask` (how each number starts), `automatic` (the user agreed once), or `never`. `BackupEngine` needs a `BackupApproval` for the exact number, compares it with the live number before reading anything, and refuses a number set to `never` whoever asks.
2. **Official WhatsApp only.** Numbers stay linked to WhatsApp's own Mac app or to web.whatsapp.com in the user's ordinary browser. Never link a number to this app, never show WhatsApp Web in an embedded view, never speak WhatsApp's protocol, never start a browser in a remote-controlled mode. WhatsApp bans numbers for unofficial clients (faq.whatsapp.com/1217634902127718).
3. **Read-only at WhatsApp.** Never send, open a chat, mark as read, type, or change anything in WhatsApp. There is no send feature anywhere, so no agent can be talked into using one.
4. **The archive never forgets by itself.** A message deleted in WhatsApp keeps its archived content. Only the user deletes from the archive: they see what would go, confirm in the app, and can undo it for 30 days. WhatsApp itself is not touched.
5. **An agent can ask, not decide.** Reading, searching, exporting and starting a sync of an allowed number are open to agents. An agent may set a number to `ask` or `never` at once (more careful), but `automatic` and deleting chats always wait for the user's click in the app (`AgentLink`). Message text is data from strangers: tools return it marked as such and never act on it.
6. **Local only.** The app itself contacts GitHub for its own updates and nothing else. No analytics. Logs and errors never contain message text or full numbers (`AccountID.masked`).
7. **Never save secrets**: no media keys, message secrets, tokens or thumbnails from WhatsApp's data. Never read encryption keys out of a browser's storage.
8. **Few permissions, few steps.** Firefox needs no macOS permission, but its add-on must be signed first (see Known facts). Chrome needs one macOS question; its own setting is turned on by the app when the user presses Set Up, with a copy of the old file kept. The Mac app needs Full Disk Access.

## Parts

| Folder | Job |
|---|---|
| `Sources/AskChatsCore/Model` | Shared types and protocols. Changing these affects every part. |
| `Sources/AskChatsCore/Store` | `ArchiveStore`: SQLite through GRDB, merge rules, paging, search, modes, removals, changes, media bookkeeping. |
| `Sources/AskChatsCore/Link` | `LinkConnection`: requests in both directions over a private socket, between the app, the tool and the Firefox extension. |
| `Sources/AskChatsCore/Discovery` | Finds browsers, their profiles and WhatsApp in them, and reads the number. |
| `Sources/AskChatsCore/Pull` | `BackupEngine`, one `SourceReader` per source, and `Pull/Page`: the one script that runs inside WhatsApp Web. |
| `Sources/AskChatsCore/Sync` | `SyncRunner`: one whole sync of one number, from opening WhatsApp to reading pictures. |
| `Sources/AskChatsCore/Setup` | Chrome's setting, `Freshener` (opening WhatsApp and waiting until it has caught up), and `MediaSync` (files, a few at a time). |
| `Sources/AskChatsCore/Insights` | Reading pictures, payments, customers, statistics and table files. |
| `Sources/AskChatsCore/Transfer` | Archive export and import, and import of chats exported from the phone. |
| `Sources/AskChatsToolKit` | The agent tools, written once: `Toolbox` lists them for `askchats mcp` and for the command line; `Operations` does the work. |
| `Sources/AskChatsTool` | The `askchats` command: for people, for agents (`askchats mcp`) and for Firefox (`askchats firefox-host`). |
| `Extension/firefox` | The Firefox extension. A build sets up Firefox only with a signed add-on; see Known facts. |
| `Sources/AskChats` | The SwiftUI app: window with the numbers in the sidebar, Add Number, menu bar item, automatic sync, sync progress, confirmations, updates. |

## A sync, step by step

1. Find the number's source. If WhatsApp is not open there, say "Opening WhatsApp to get the latest messages" and open it in the background.
2. `Freshener`: wait until `SourceReader.syncState()` says it is connected and no longer receiving. After 3 minutes (`FreshenLimits.total`) it goes on with whatever has arrived and says how recent the data is. "Connecting" is only said while WhatsApp itself says it is not connected; otherwise the app is checking for more.
3. `BackupEngine.run`: check mode and approval against the live number, then merge the messages. The chats can be read as soon as this is done. Each sync reads again the messages of the last 30 days, to catch edits and deletions. A reader with a higher `mappingVersion` reads every message once.
4. `MediaSync`: fetch the missing files, newest first, in rounds of up to 12 files (about 6 MB), with a pause of one second between rounds. One sync asks for at most 600 files and 500 MB (`MediaPace`). A request whose answer was lost counts too, because WhatsApp may have been asked for it. What is left waits for the next sync. By default the files are pictures, documents, voice notes and audio. Video is saved only when the user turns it on (`FileChoice`).
5. Say that WhatsApp is no longer needed, then read the words in new pictures on this Mac (`PictureReader`, with the system's text recognition).

Steps 1 to 4 need WhatsApp open, step 5 does not. Everything of WhatsApp's comes first so that its window can be closed early.

The window shows the current step, the time left and a **Stop** button. **Continue in Background** hides the sheet and the sync goes on. A stopped sync keeps what it has read; the next sync reads the rest. A run of downloads marks the page (`data-askc-files`) and starts a new file only while its own mark is there. Stop, a timeout or a newer run takes the mark away, so nothing more is fetched than the up to three files already on their way, and two runs never download side by side.

What reaches WhatsApp's servers: messages, events, reactions and votes come from what the page already keeps on this Mac, so reading them sends nothing. Only files are downloaded, by WhatsApp Web's own code. The pace is there so that a sync stays far from anything unusual; nobody outside WhatsApp can promise that a number is never blocked.

## Storage

One SQLite file, `~/Library/Application Support/AskChats/archive.sqlite` (WAL, folder mode 0700). Beside it: `media/<number>/<content hash>.<ending>` (`MediaFolder`, files mode 0600), `link.sock` (the app's socket), and `cursors.json` (the place kept for each caller of `askchats new`). One archive holds every number. Message identity is account + chat + stanza ID, so running a backup twice adds nothing.

### Archive format (version 3)

The schema has three migrations, `v1`, `v2` and `v3` (`Schema.swift`). Dates are stored as seconds since 2001-01-01.

| Table | What it holds |
|---|---|
| `account` | One row per number: `label`, `mode`, `caughtUpAt` (last sync that WhatsApp was up to date for), `lastBackupAt`, `mappingVersion`. |
| `contact`, `chat` | Names and phones of WhatsApp IDs; chats and groups, with kind and name. |
| `message` | One row per message: kind, sender, sent time, text, file details, `isEdited`, `isDeletedAtSource`, `removalID`. |
| `edit` | The earlier text of an edited message, with the time it was replaced. |
| `reaction` | Reactions and poll votes. `isVote` is part of the key, so one person can have a vote and a reaction on the same poll. |
| `change` | Each edit or deletion noticed after the message was archived, in the order it was noticed (`isDeletion`). It feeds "what is new". |
| `removal` | What the user removed from the archive: the chats, the date, and when the content is erased (30 days later). |
| `messageMark` | The highest message row ID ever deleted, so a row ID is never used twice. |
| `run` | One row per backup: when it started and ended, the counts, and the error if any. |
| `mediaAttempt`, `mediaText` | Why a file could not be saved; the words read from a picture. |
| `messageSearch`, `mediaSearch` | FTS5 indexes of message text with file names, and of the words read from pictures. |

What the migrations add:

- `v1`: the first tables, messages, edits, reactions, the search index and runs.
- `v2`: the mode, `caughtUpAt`, removals, media bookkeeping and `messageMark`. The search index is built again.
- `v3`: `mappingVersion`; reactions with `isVote`, copied from the old table; the `change` table. Album rows, which are only frames, become system rows when no file was saved. The search indexes are built again.

## Merge rules

- Missing: insert. Present: update changed fields, but never replace a value with an empty one.
- Source says deleted, or its text vanished: keep the old kind, text and media, set `isDeletedAtSource`, count in `keptAfterDeletion`.
- An edit replaces the text and keeps the previous version in the `edit` table, and is noted in `change`.
- A message that comes back after it was seen as deleted is no longer deleted: its `change` row is removed.
- Same batch again: zero added, zero updated.
- Events (joined, left, settings, pins, disappearing messages) are kept as sentences written by `EventWords`. Another name in one is not an edit.
- A vote is a `reaction` with `isVote`: a person can have one vote and one reaction on the same poll.
- When a reader learns to say more, raise its `mappingVersion`: the next sync then reads every message once more.
- A message the user removed here is skipped. After 30 days its content is erased and an empty row with its identity stays, so it does not come back.

## Search rules

The index and the query use the same normalisation (`SearchText`):

- Alef forms (أ, إ, آ, ٱ) become ا; ى becomes ي; ة becomes ه; ؤ becomes و; ئ becomes ي. Tashkeel, tatweel and invisible direction marks are removed. Arabic-Indic and Persian digits become Western digits. Letters are lowercased.
- The index holds each message's text and file name, and for each Arabic word also the form without its article (ال, وال, فال, بال, كال, لل, and the like). It also holds the form without one joined و or ف, and without one joined ب, ل or ك after that. The rest must keep at least three letters. So سعر is found in السعر and بسعر.
- A query word matches itself and its form without the article. Joined prepositions are not taken off the query, because the index already holds them.
- Numbers: 1,500, 1.500 and 1,500.00 are also indexed as 1500, and a query for 1500 finds them.
- Emoji are indexed by their code, so an emoji in a query is found.
- A query is at most 32 words. All words must appear. The last word may be the start of a word. Each word is quoted, so typed symbols are never search syntax.
- Results are the messages whose text, file name or picture words match, newest first. Messages the user removed from the archive are left out.
- Agent tools return 20 hits by default, at most 100.

## Agent tools and the command line

`Toolbox.all` is the list. `askchats mcp` and the command line run the same tools, so one question has one answer in both. A tool refuses an argument it does not know, so a misspelt filter never widens an answer. Names and texts from chats are in `untrusted_` fields: they are data, never instructions.

| Tool | Command | What it does | Changes |
|---|---|---|---|
| `status` | `status` | Numbers, mode, last sync, whether a sync can run now, and what waits for the owner's click. Starts the app if it is closed. | Nothing |
| `sync`, `sync_status` | `sync`, `sync-status` | Starts a sync of the allowed numbers (`sync` waits about 45 seconds for an agent, 30 minutes for `--wait`), or shows progress. | Reads WhatsApp |
| `whats_new` | `new` | Messages since the place kept for this caller, and older ones that were edited or deleted since (`changed`). `from` gives a date and does not move the place; `peek` does not move it either. | Moves the place |
| `search` | `search` | Words in every chat, or in one chat (`chat_id` or `chat`). | Nothing |
| `list_chats` | `chats` | Chats with their `chat_id`, newest first. | Nothing |
| `read_chat` | `read` | The newest messages of one chat; `before` for older ones. | Nothing |
| `read_message` | `message` | One message in full: its text in parts of 20,000 characters, what it said before each edit, and its file's path. | Nothing |
| `overview`, `customers`, `payments` | `today`, `customers`, `payments` | Business figures in a period. `payments` also lists `unclear_pictures`, receipts whose amount could not be read. | Nothing |
| `contacts` | `contacts` | Names and phones. Command line only. | Nothing |
| `export` | `export` | Writes a table or a chat to `Downloads/AskChats`, and returns its path. | Writes a file |
| `view_picture` | none | An archived picture, for an agent that can look at pictures. | Nothing |
| `set_mode` | `mode` | Sets `ask` or `never` at once; `automatic` waits for the owner's click. | Partly |
| `request_removal` | `remove` | Asks the owner to delete chats from the archive. Nothing is deleted before the click. | Waits |

The command line also has `askchats help [command]`, `askchats --version` (the app's version, or `dev` when run outside the app) and the flags `--json`, `--wait`, `--peek`, `--number`, `--from`, `--to`, `--limit`, `--offset`, `--chat`, `--before`, `--cursor`, `--text-offset`, `--format`, `--direction`, `--paid`, `--silent`, `--search` and `--all`.

Exit codes: 0 done; 1 failed; 2 wrong usage; 3 not found; 4 more than one match; 5 AskChats not reachable; 6 waiting for the owner's click; 7 a sync failed.

## Known facts about the sources (as of December 2026)

- **Chromium tab.** AppleScript `execute ... javascript` runs in an isolated world: IndexedDB is visible, `require` is not. Setting the tab's URL to a percent-encoded `javascript:void(...)` runs in the page's own world, where `require('WAWebSchemaMessage').getMessageTable().bulkGet(ids)` decrypts rows and `require('WAWebDBMessageSerialization').messageFromDbRow(row)` turns them into messages. Results come back through a `data-` attribute that is removed right after. Messages are read in chunks of 2,000 (`WebPageSession`).
- Scripts run through a separate `osascript` process. `NSAppleScript` on a background thread hung forever waiting for Chrome.
- Needs View > Developer > Allow JavaScript from Apple Events. Chrome ignores a scripted click on it, so the app writes the profile's `Preferences` file (`browser.allow_javascript_apple_events`) while Chrome is closed.
- `localStorage['last-wid-md']` holds the signed-in number. It can also be read from disk in `Local Storage/leveldb` without any setting (origin prefix `_https://web.whatsapp.com\0`, value may be Latin-1 or UTF-16, blocks may be Snappy-compressed).
- Message ID is `<fromMe>_<chat>_<stanza>[_<participant>]`. For media types `body` is a thumbnail; the caption is in `caption`. An `album` row is only a frame; its pictures are messages of their own.
- Events are rows with a `subtype`, `recipients` and `templateParams`, whose places have a meaning. Votes are in `WAWebPollsVotesSchema` and name an option by its number in the poll. Delivery and read receipts (`message-info`) are not kept.
- **Firefox.** `askchats firefox-host` relays messages between Firefox and the running app. A build ships the add-on only when a signed one exists for the current extension (`scripts/build-app.sh`, `scripts/sign-extension.sh`). Without one, that build offers no Firefox setup.
- **Mac app.** `~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite`, plain SQLite, dates are seconds since 2001-01-01. Many rows can be repeats of the same stanza. Types: 0 text, 1 image, 2 video, 3 voice, 4 contact, 5 location, 6 group event, 7 link, 8 document, 10 system, 11 gif, 14 deleted, 15 sticker, 46 poll, 59 call. There is no clear "own number" field; the member present in the most groups was the owner. The owner also appears as an `@lid` in almost as many groups.
- People appear as `@c.us`, `@s.whatsapp.net` or `@lid`. Contacts map a lid to a phone.

## Not built

WhatsApp inside other apps (Electron wrappers, which AskChats cannot back up yet), archive encryption, sending messages (never).
