# Receiving updates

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
