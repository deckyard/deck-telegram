<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Design

## Scope

The deck is a client for the Telegram™ Bot API: a `Bot` (token and API base
URL) sends messages (`sendMessage`, `sendMessageWith`,
`sendMessageWithKeyboard`), photos by URL or file id (`sendPhoto`), local
files (`sendPhotoFile`, `sendDocumentFile`) and chat actions, edits its
messages and their keyboards (`editMessageText`,
`editMessageTextWithKeyboard`, `editMessageReplyMarkup`), sets its command
menu (`setMyCommands`, `getMyCommands`, `deleteMyCommands`), identifies
itself with `getMe`, and receives updates by long polling (`getUpdates`,
`getUpdatesRaw`) or through a webhook (`setWebhook`, `webhookUpdate`,
`parseWebhook`). Button presses are acknowledged by `answerCallbackQuery`.

It deliberately covers an interactive bot's loop, not the whole API:

- **Typed messages and button presses only.** `Update` is tagged with its
  kind; the message kinds and button presses are parsed, any other kind is
  tagged and its JSON is in `getUpdatesRaw`. `Message` carries the
  text-relevant fields and the sender.
- **No chat administration, payments, games, stickers or inline mode.** Each
  is a call through the same request core when someone needs it. Command
  menus have no scopes or languages: the default menu only.
- **No automatic retry.** Flood control is reported (`retryAfter`);
  `waitForRetry` waits it out when the caller decides to retry.

## Decisions

- **A deck, not a bundled module.** A client for one vendor's API belongs in
  the deck ecosystem. The deck is one of the bundled modules that `jennifer`
  moves out (M30.1 in its milestones, formerly M28.32) and keeps the module's
  surface, so migrating changes only the import. It adds `getUpdatesRaw` and
  `parseUpdate`, without which button presses could not be received, and
  throws a `telegram` error where the module threw a `json` one for a field
  of the wrong type.
- **No state but the `Bot`.** The caller holds the bot and the polling
  `offset` and advances it past each processed update; the deck keeps no
  session, so a restart resumes where the caller says.
- **Form-encoded calls, multipart uploads.** Ordinary methods POST
  `application/x-www-form-urlencoded` parameters. File uploads build a
  `multipart/form-data` body (`buildUpload`, pure and testable) and send it as
  raw bytes, since a string round trip would corrupt binary files.
- **Long-poll deadline follows the poll.** `getUpdates` sets the HTTP
  deadline a few seconds beyond the long-poll `timeout`; other calls use a
  30-second deadline.
- **Keyboards as values.** `urlButton` and `inlineButton` build a `Button`
  with exactly one action, and `renderInlineKeyboard` turns rows of them into
  the `reply_markup` JSON.
- **`botWith` takes any base URL**, for a self-hosted Bot API server or a
  test endpoint.
- **Updates are tagged, not dropped.** `parseUpdate` sets `kind` to the
  update's payload field (Telegram sends one per update), fills `message` for
  the four message kinds and `callbackQuery` for a button press. `hasMessage`
  keeps its meaning, a new message, so a loop written for 0.4.0 does not
  start answering edits.
- **A webhook needs its secret token.** `setWebhook` refuses a missing or
  malformed one, and `parseWebhook` / `webhookUpdate` compare the
  `X-Telegram-Bot-Api-Secret-Token` header before the body is decoded,
  comparing SHA-256 digests with `hash.equal`, so neither the content nor the
  length of the secret shows in the timing, so an unauthenticated request never reaches the
  JSON parser. `webhookUpdate` turns a refusal into `web.WebError` 401 or 400,
  which `web` answers as such instead of a 500.
- **Inputs Telegram would refuse are refused locally**: an empty message or
  edit text, a message id below 1, a button without a label or without
  exactly one action, callback data over 64 bytes, an empty callback id or an
  answer over 200 characters, a malformed command or description, a
  duplicate command, more than 100 commands, a non-https webhook URL, a
  long-poll timeout outside 0-3600 seconds. The 4096-character text limit is
  left to Telegram, which counts it after parsing the markup.
- **Replies and updates are read strictly.** A message needs `message_id`,
  `chat` and `date`, a user `id`, `is_bot` and `first_name`, a button press
  `id` and `from`, and every reply its `result`; a payload of another type or
  without them is a `telegram` error, not a zero-valued struct. A webhook body
  like that is answered 400.

## Errors

`TelegramError` (kind `"telegram"`) is the one struct for every error of that
kind:

- an API error (`{"ok": false}`) carries Telegram's `description` as the
  message, its `errorCode`, the reply's HTTP `status`, and the parameters
  `retryAfter` (flood control, `429`) and `migrateToChatId` (a group that
  became a supergroup);
- a reply that is not JSON, lacks `ok` or has a field of the wrong type, and
  a transport failure with malformed framing, have `errorCode` 0.

The generic kinds go on instead: a socket failure (refused, reset, failed
lookup, TLS) is `http`'s `net.NetError` (kind `"net"`, with `op`, `reason`,
`sent` and `replied`); a reply over `http`'s body cap or past `json`'s
decoding caps is kind `"limit"`, a deadline `"timeout"`, a connection closed
mid-answer `"closed"` and a cancelled task `"cancelled"`. A caller can so
tell a stalled long poll from an API error by its kind.

## Security and limits

- **The token is in the URL path** (`/bot<TOKEN>/<method>`), as the Bot API
  requires, so any text that may carry the URL is passed through
  `redactToken`: every transport error the deck rethrows, the generic kinds
  and the `net.NetError` included (its message names only the host and port, and is redacted all
  the same, with its kind and fields kept). `redactToken` also catches the
  token with its `:` percent-encoded, and is exported for the caller's own
  logs.
- **The base URL is used as given.** The default is
  `https://api.telegram.org`; a plain `http://` base passed to `botWith`
  sends the token in the clear, which is meant only for a local test server
  or a self-hosted API server on a trusted network.
- **Hostile replies.** A proxy's HTML error page, a missing `ok` or a
  wrongly typed field is a `telegram` error, never a raw `json` one; body
  size and JSON nesting are capped by `http` and `json` (kind `"limit"`).
- **Uploads read the whole file** into memory before sending; Telegram's own
  upload limits apply on its side.

## Testing and validation

`src/telegram_test.j` covers form encoding, response checking (API errors
with every parameter, missing `ok`, wrongly typed fields), user, message,
tagged update and callback parsing, keyboards, edits, command menus, webhook
setup and secret checks, `waitForRetry`, multipart bodies and token
redaction. `webhookUpdate` runs in a `web` app on a loopback port and is
shown to answer 200, 401 and 400. The API calls go to an `httpd` server on a loopback port through
`botWith`, which checks the method path, form fields and uploaded bytes and
answers with canned Bot API replies, including a non-JSON proxy page. A
refused connection is shown to arrive as a `net.NetError` without the
token, and an over-deep reply as kind `"limit"`.

The tests never reach Telegram. `examples/send.j` sends a message when
`TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` are set and does nothing
otherwise, so CI runs it offline.

## Known limitations and open questions

- Update kinds other than messages and button presses are tagged only; read
  them with `getUpdatesRaw`.
- The edit verbs take a chat message; a button under an inline-mode message
  (`inlineMessageId`) is not editable through the deck.

## Dependencies on the interpreter

- The floor is `>=0.28.0` (the calls 0.29.0 removes are replaced by their 0.28.0 forms), for the UTF-8 codecs of `encoding.encode` /
  `decode` and `strings.replicate`; the bundled module is deprecated from
  0.26.0 (M30.1).
- `http.requestRawBody` for binary uploads, `multipart`, and `web` for
  `webhookUpdate`, which stay in the interpreter after the bundled modules
  are removed; `hash.equal` for the constant-time token check.
- Thrown error structs (M28.50, M28.51); kind `"limit"` for caps (M28.54,
  M28.68); `net.NetError` for socket failures (M28.65). On an interpreter
  without transport error kinds a socket failure is a `TelegramError`.
- `http` needs the `net` capability, so the deck runs on the default
  `jennifer` binary; `jennifer-tiny` has no network driver.
