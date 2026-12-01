<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# telegram cheatsheet

Every export of `@deckyard/telegram`. Background is in
[the introduction](index.md).

```jennifer
import "@deckyard/telegram/" as telegram;
```

API calls throw a `TelegramError` (kind `"telegram"`) on `{"ok": false}`, a
non-JSON reply or a transport failure, with the token removed from the message.
A socket failure is `http`'s `net.NetError` (kind `"net"`); a reached cap, a
deadline, a connection closed mid-answer and a cancelled task keep their kinds
`"limit"`, `"timeout"`, `"closed"` and `"cancelled"`.

## Types

### `Bot`

| Field | Meaning |
|---|---|
| `token as string` | bot token from BotFather™ |
| `baseUrl as string` | API base URL, no trailing slash |

### `User`

| Field | Meaning |
|---|---|
| `id as int` | user id |
| `isBot as bool` | whether the user is a bot |
| `firstName as string` | first name |
| `username as string` | username, `""` if none |

### `Message`

| Field | Meaning |
|---|---|
| `messageId as int` | message id |
| `chatId as int` | chat id |
| `text as string` | text, `""` for non-text messages |
| `date as int` | send time, Unix seconds |
| `from as User` | the sender; zero in a channel |

### `Update`

| Field | Meaning |
|---|---|
| `updateId as int` | update id; poll from this + 1 next |
| `kind as string` | the payload: `"message"`, `"edited_message"`, `"channel_post"`, `"edited_channel_post"`, `"callback_query"`, any other update field, or `""` |
| `hasMessage as bool` | whether this is a new message (kind `"message"`) |
| `message as Message` | the message of the four message kinds, zero otherwise |
| `callbackQuery as CallbackQuery` | the button press of kind `"callback_query"`, zero otherwise |

### `Button`

| Field | Meaning |
|---|---|
| `text as string` | label |
| `url as string` | URL to open, `""` for a callback button |
| `callbackData as string` | callback payload, `""` for a URL button |

### `CallbackQuery`

| Field | Meaning |
|---|---|
| `id as string` | id to pass to `answerCallbackQuery` |
| `from as User` | who pressed the button |
| `data as string` | the button's callback data |
| `messageId as int` | message the button belongs to, 0 if absent |
| `chatId as int` | chat of that message, 0 under an inline-mode message |
| `inlineMessageId as string` | the inline-mode message's id, `""` for a chat message |

### `BotCommand`

| Field | Meaning |
|---|---|
| `command as string` | the command without `/`, 1-32 of a-z, 0-9, `_` |
| `description as string` | 1-256 characters |

### `WebhookInfo`

| Field | Meaning |
|---|---|
| `url as string` | webhook URL, `""` while polling |
| `hasCustomCertificate as bool` | a self-signed certificate was uploaded |
| `pendingUpdateCount as int` | updates waiting for delivery |
| `lastErrorDate as int` | Unix time of the last delivery error, 0 if none |
| `lastErrorMessage as string` | that error, `""` if none |
| `maxConnections as int` | simultaneous delivery connections |
| `ipAddress as string` | the address Telegram resolved the URL to |

### `TelegramError`

Every error of kind `"telegram"`.

| Field | Meaning |
|---|---|
| `kind as string` | always `"telegram"` |
| `message as string` | `telegram: ` and Telegram™'s description, or what went wrong |
| `errorCode as int` | Telegram's `error_code` (400, 403, 429, ...); 0 when not an API error |
| `retryAfter as int` | under flood control, seconds to wait before retrying; 0 otherwise |
| `migrateToChatId as int` | a group's new supergroup chat id; 0 otherwise |
| `status as int` | the reply's HTTP status; 0 when none was read |

## Bots

| Function | Returns | Notes |
|---|---|---|
| `telegram.bot(token)` | `Bot` | public API |
| `telegram.botWith(token, baseUrl)` | `Bot` | self-hosted server or test endpoint |
| `telegram.getMe(b)` | `User` | token check |

## Sending

| Function | Returns | Notes |
|---|---|---|
| `telegram.sendMessage(b, chatId, text)` | `Message` | an empty text is a `telegram` error, nothing sent (all send and edit verbs) |
| `telegram.sendMessageWith(b, chatId, text, parseMode)` | `Message` | `"Markdown"`, `"MarkdownV2"`, `"HTML"` or `""` |
| `telegram.sendMessageWithKeyboard(b, chatId, text, rows)` | `Message` | inline keyboard |
| `telegram.sendPhoto(b, chatId, photo, caption)` | `Message` | URL or file id |
| `telegram.sendPhotoFile(b, chatId, filePath, contentType)` | `Message` | multipart upload |
| `telegram.sendDocumentFile(b, chatId, filePath, contentType)` | `Message` | multipart upload |
| `telegram.sendChatAction(b, chatId, action)` | `bool` | `"typing"`, `"upload_photo"`, ... |

## Keyboards and callbacks

| Function | Returns | Notes |
|---|---|---|
| `telegram.urlButton(text, url)` | `Button` | opens a link; empty label or URL: `telegram` error |
| `telegram.inlineButton(text, callbackData)` | `Button` | sends a callback query; data 1-64 bytes |
| `telegram.renderInlineKeyboard(rows)` | `string` | the `reply_markup` JSON; checks every button again (literals too) |
| `telegram.parseCallbackQuery(update)` | `CallbackQuery` | from a raw update (`getUpdatesRaw`); `id` is `""` when it is not a button press |
| `telegram.answerCallbackQuery(b, callbackId, text)` | `bool` | stops the client's spinner; an empty id or a text over 200 characters is refused |

## Editing messages

| Function | Returns | Notes |
|---|---|---|
| `telegram.editMessageText(b, chatId, messageId, text)` | `Message` | Telegram drops the keyboard; empty text or id below 1: `telegram` error, nothing sent |
| `telegram.editMessageTextWithKeyboard(b, chatId, messageId, text, rows)` | `Message` | text and keyboard; `[]` removes the keyboard |
| `telegram.editMessageReplyMarkup(b, chatId, messageId, rows)` | `Message` | keyboard only; `[]` removes it |

## Command menu

| Function | Returns | Notes |
|---|---|---|
| `telegram.botCommand(command, description)` | `BotCommand` | checked entry |
| `telegram.setMyCommands(b, commands)` | `bool` | every entry checked, no duplicates, at most 100 |
| `telegram.getMyCommands(b)` | `list of BotCommand` | |
| `telegram.deleteMyCommands(b)` | `bool` | |

## Receiving

| Function | Returns | Notes |
|---|---|---|
| `telegram.getUpdates(b, offset, timeoutSec)` | `list of Update` | long poll, `timeoutSec` 0-3600 seconds; every update, tagged by `kind` |
| `telegram.getUpdatesRaw(b, offset, timeoutSec)` | `list of json.Value` | the same poll, every update as decoded JSON |
| `telegram.parseUpdate(update)` | `Update` | one raw update; throws `telegram` without `update_id`, or with a message or button press missing a field Telegram always sends |

## Webhooks

| Function | Returns | Notes |
|---|---|---|
| `telegram.setWebhook(b, url, secretToken)` | `bool` | `https://` URL; token 1-256 of A-Z, a-z, 0-9, `_`, `-` (required) |
| `telegram.deleteWebhook(b, dropPendingUpdates)` | `bool` | back to `getUpdates` |
| `telegram.getWebhookInfo(b)` | `WebhookInfo` | |
| `telegram.webhookUpdate(ctx, secretToken)` | `Update` | in a `web` route: the token header checked first; `web.WebError` 401 / 400 for a refused request |
| `telegram.parseWebhook(secretHeader, body, secretToken)` | `Update` | the same, pure; `TelegramError` with `status` 401 / 400 |

| Constant | Value |
|---|---|
| `WEBHOOK_SECRET_HEADER` | `"X-Telegram-Bot-Api-Secret-Token"` |

## Helpers

| Function | Returns | Notes |
|---|---|---|
| `telegram.buildUpload(field, chatId, filename, contentType, data)` | `multipart.Built` | an upload form, not sent |
| `telegram.redactToken(s, token)` | `string` | removes the token from a string |
| `telegram.waitForRetry(e, maxWaitSec)` | `bool` | sleeps a 429's `retryAfter` and returns true; false when there is none or it is longer than `maxWaitSec` |
