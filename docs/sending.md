# Sending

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
