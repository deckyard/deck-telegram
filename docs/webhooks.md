# Webhooks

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
