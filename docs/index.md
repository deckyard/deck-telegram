<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# @deckyard/telegram

A client for the [Telegram™ Bot API](https://core.telegram.org/bots/api) over
Jennifer's `http` module: send messages, photos and files, attach inline
keyboards and edit them on a button press, set the command menu, and receive
updates by polling or through a webhook. The full API is on the
[cheatsheet](cheatsheet.md).

## Conventions

Snippets assume this import:

```jennifer
import "@deckyard/telegram/" as telegram;
```

The trailing slash resolves to the entry module.

## A bot

```jennifer
def bot as telegram.Bot init telegram.bot(os.getEnv("TELEGRAM_BOT_TOKEN"));
def me as telegram.User init telegram.getMe($bot);
```

`bot` talks to `https://api.telegram.org`; `botWith(token, baseUrl)` points at
a self-hosted Bot API server or a test endpoint. A `Bot` is a plain value with
no connection state. The token travels in the request path, so read it from the
environment and never log a request URL.

## Sending

```jennifer
telegram.sendMessage($bot, 12345678, "deploy finished");
telegram.sendMessageWith($bot, 12345678, "*deploy* finished", "MarkdownV2");
telegram.sendPhoto($bot, 12345678, "https://example.org/chart.png", "today");
telegram.sendChatAction($bot, 12345678, "typing");
```

Each returns the sent `Message` (`sendChatAction` returns `true`). Chat ids
are ints; group and channel ids are negative.

With `"HTML"`, `"Markdown"` or `"MarkdownV2"`, Telegram reads markup in the
whole text. Escape text from elsewhere (a user name, a commit message) as that
parse mode requires before you interpolate it, or send it with `parseMode` set
to `""`.

Local files go up as `multipart/form-data`:

```jennifer
telegram.sendPhotoFile($bot, 12345678, "chart.png", "image/png");
telegram.sendDocumentFile($bot, 12345678, "report.pdf", "");
```

An empty content type lets Telegram detect it. `buildUpload` builds the same
form without sending it. The request timeout is an idle timeout, so a large
upload on a slow link is not cut off while data keeps flowing.

## Inline keyboards

A keyboard is a list of rows of buttons. `urlButton` opens a link;
`inlineButton` sends its data back to the bot as a callback query.

```jennifer
def rows as list of list of telegram.Button init [
    [telegram.urlButton("Logs", "https://ci.example.com/1234")],
    [telegram.inlineButton("Retry", "retry:1234"), telegram.inlineButton("Ignore", "ignore")]
];
telegram.sendMessageWithKeyboard($bot, 12345678, "build 1234 failed", $rows);
```

`renderInlineKeyboard` gives the `reply_markup` JSON on its own.

## Receiving updates

`getUpdates` long-polls. Pass the last processed `updateId + 1` as the offset,
so Telegram drops what you have seen. Each `Update` is tagged by its `kind`:
the four message kinds (`"message"`, `"edited_message"`, `"channel_post"`,
`"edited_channel_post"`) fill `message`, a button press (`"callback_query"`)
fills `callbackQuery`, and any other kind is tagged only. `hasMessage` is true
for a new message alone, so an edit is not answered as a new one.

```jennifer
def offset as int init 0;
while (true) {
    for (def u in telegram.getUpdates($bot, $offset, 30)) {
        $offset = $u.updateId + 1;
        if ($u.hasMessage) {
            telegram.sendMessage($bot, $u.message.chatId, "hi " + $u.message.from.firstName);
        }
    }
}
```

`getUpdatesRaw` returns the same updates as decoded JSON, for the kinds the
deck does not read (`my_chat_member`, `inline_query`, ...).

## An interactive bot

A button press names its chat and message, so the bot can answer it by
editing the message the button sits under. Acknowledge every press with
`answerCallbackQuery`, or the client keeps its spinner going:

```jennifer
def rows as list of list of telegram.Button init [[
    telegram.inlineButton("+1", "inc"),
    telegram.inlineButton("Reset", "reset")
]];
def count as int init 0;
def offset as int init 0;
while (true) {
    for (def u in telegram.getUpdates($bot, $offset, 30)) {
        $offset = $u.updateId + 1;
        try {
            if ($u.hasMessage and $u.message.text == "/start") {
                telegram.sendMessageWithKeyboard($bot, $u.message.chatId, "count: 0", $rows);
            } elseif ($u.kind == "callback_query") {
                def cq as telegram.CallbackQuery init $u.callbackQuery;
                def next as int init 0;
                if ($cq.data == "inc") {
                    $next = $count + 1;
                }
                telegram.answerCallbackQuery($bot, $cq.id, "");
                if ($cq.chatId != 0 and $next != $count) {
                    telegram.editMessageTextWithKeyboard(
                        $bot,
                        $cq.chatId,
                        $cq.messageId,
                        "count: {$next}",
                        $rows);
                }
                $count = $next;
            }
        } catch (e) {
            io.printf("update %d failed (%s): %s\n", $u.updateId, $e.kind, $e.message);
        }
    }
}
```

Each update is handled in its own `try`: an API error for one (a user who
blocked the bot answers 403) is logged, and the loop goes on. Telegram refuses
an edit that changes nothing ("message is not modified"), hence the
`$next != $count` check.

`editMessageText` replaces the text alone; Telegram then drops the keyboard.
`editMessageTextWithKeyboard` sends one along, and `editMessageReplyMarkup`
changes only the keyboard (`[]` removes it). A press under an inline-mode
message has `chatId` 0 and an `inlineMessageId` instead; the edit verbs take a
chat message.

The command menu is what a user sees after typing `/`:

```jennifer
telegram.setMyCommands($bot, [
    telegram.botCommand("start", "Show the counter"),
    telegram.botCommand("help", "What this bot does")
]);
```

`botCommand` and `setMyCommands` check each entry (1-32 of `a-z`, `0-9`, `_`,
a description of 1-256 characters, no command twice) before anything is
sent. `getMyCommands` reads the menu back and `deleteMyCommands` clears it.

## Webhooks

Instead of polling, Telegram can post each update to an HTTPS URL. The secret
token given to `setWebhook` comes back in the
`X-Telegram-Bot-Api-Secret-Token` header of every delivery, and is what tells
Telegram's requests from anyone else's; the deck requires one.

```jennifer
telegram.setWebhook($bot, "https://bot.example.org/telegram", os.getEnv("TELEGRAM_WEBHOOK_SECRET"));
```

In a `web` app, `webhookUpdate` checks the header (in constant time) before
it reads the body, and answers a request without the right token with 401 and
a body that is not an update with 400:

```jennifer
func telegramHook(ctx as web.Context) {
    def u as telegram.Update init telegram.webhookUpdate($ctx, $secret);
    try {
        if ($u.hasMessage) {
            telegram.sendMessage($bot, $u.message.chatId, "you said: " + $u.message.text);
        }
    } catch (e) {
        io.eprintf("update %d failed (%s)\n", $u.updateId, $e.kind);
    }
    web.text($ctx, 200, "");
}
```

Answer 200 even when handling the update failed: any other status makes
Telegram deliver the same update again.

`parseWebhook(header, body, secret)` does the same without `web`, throwing a
`TelegramError` with `status` 401 or 400. `deleteWebhook` switches back to
polling (`getUpdates` fails while a webhook is set), and `getWebhookInfo`
reports the URL, pending updates and the last delivery error.

## Errors

Every API call throws a `telegram.TelegramError` (kind `"telegram"`) when
Telegram answers `{"ok": false}` (the message is Telegram's `description`), when
the reply is not JSON or has a field of the wrong type, or when the request fails
in transport with malformed framing. The generic kinds go on instead: a socket
failure (refused or reset, DNS, TLS) is `http`'s `net.NetError` (kind `"net"`,
with `op`, `reason`, `sent` and `replied`), a reply over `http`'s body cap or
past `json`'s decoding caps is kind `"limit"`, a deadline (a long poll that
outlives its read deadline included) `"timeout"`, a connection closed
mid-answer `"closed"`, a cancelled task `"cancelled"`. Transport errors,
those included, have the token removed from the message; `redactToken` does
the same for your own logs.

An API error carries Telegram's `errorCode`, the reply's HTTP `status`, and its
parameters: `retryAfter` under flood control (429), `migrateToChatId` when a
group became a supergroup. Every error of kind `"telegram"` is a
`TelegramError`, so the fields are safe to read once the kind matches:

`waitForRetry` waits out flood control: it sleeps the error's `retryAfter`
and returns true, or returns false at once when there is nothing to wait for
or the wait is longer than the bound, so a send can be retried in a loop:

```jennifer
while (true) {
    try {
        telegram.sendMessage($bot, $chat, "hi");
        break;
    } catch (e) {
        if ($e.kind != "telegram" or not telegram.waitForRetry($e, 60)) {
            throw $e;
        }
    }
}
```

## Runtime

Needs `net`, so it runs on the default `jennifer` binary. The stock
`jennifer-tiny` has no network driver and every call throws.

## Moving from `@jennifer/telegram`

Up to 0.3.0 this deck was `@jennifer/telegram`. Change the `[decks]` entry to
`"@deckyard/telegram" = "^0.5.0"` and the imports:

```jennifer
import "@deckyard/telegram/" as telegram;
```

## Moving from the standard library module

Jennifer has shipped `telegram` as a standard library module
(`modules/telegram.j`) since 0.18.0; inline keyboards, callback queries, file
uploads and `redactToken` came in 0.23.0. The module is deprecated from
Jennifer 0.26.0 and removed in 0.28.0. This deck replaces it with the same
types and functions; only the import changes:

```jennifer
import "telegram.j" as telegram;              # before
import "@deckyard/telegram/" as telegram;     # after: jvc add @deckyard/telegram
```

The deck adds `getUpdatesRaw` and `parseUpdate`, so button presses can be
received at all, and since 0.5.0 tagged updates, message edits, the command
menu, webhooks and `waitForRetry`. A reply with a field of the wrong type throws a `telegram`
error where the module threw a `json` one.

## Trademarks

Telegram™ is a trademark of Telegram FZ-LLC. Other product and company names
may be trademarks of their respective owners. They are used only to identify
the products this deck works with. This deck is an independent project, not
affiliated with, sponsored or endorsed by Telegram FZ-LLC.
