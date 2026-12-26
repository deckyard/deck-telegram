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

## Guides

| Page | What it covers |
|---|---|
| [Sending](sending.md) | messages, photos and files, formatting, inline keyboards |
| [Receiving updates](receiving.md) | polling with `getUpdates`, and a complete interactive bot |
| [Webhooks](webhooks.md) | receiving updates in a `web` app instead of polling |
| [Errors](errors.md) | `TelegramError`, flood control and the error kinds |

## Runtime

Needs `net`, so it runs on the default `jennifer` binary. The stock
`jennifer-tiny` has no network driver and every call throws.

## Trademarks

Telegram™ is a trademark of Telegram FZ-LLC. Other product and company names
may be trademarks of their respective owners. They are used only to identify
the products this deck works with. This deck is an independent project, not
affiliated with, sponsored or endorsed by Telegram FZ-LLC.
