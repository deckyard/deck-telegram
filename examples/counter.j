#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * An interactive bot: TELEGRAM_BOT_TOKEN=... jennifer run examples/counter.j
 *
 * Sets the command menu, then long-polls: /start sends a counter with two
 * buttons, and each press edits that message in place. Runs until stopped.
 * Without the variable it prints a hint and contacts nothing.
 */

use io;
use os;

import "../src/telegram.j" as telegram;

def token as string init os.getEnv("TELEGRAM_BOT_TOKEN");

if (len($token) == 0) {
    io.printf("set TELEGRAM_BOT_TOKEN to run the counter bot\n");
    exit 0;
}

# handle answers one update and returns the new count.
func handle(
    botArg as telegram.Bot,
    u as telegram.Update,
    countArg as int,
    rowsArg as list of list of telegram.Button) {
    if ($u.hasMessage and $u.message.text == "/start") {
        telegram.sendMessageWithKeyboard(
            $botArg,
            $u.message.chatId,
            "count: {$countArg}",
            $rowsArg);
        return $countArg;
    }
    if ($u.kind != "callback_query") {
        return $countArg;
    }
    def cq as telegram.CallbackQuery init $u.callbackQuery;
    def next as int init 0;
    if ($cq.data == "inc") {
        $next = $countArg + 1;
    }
    telegram.answerCallbackQuery($botArg, $cq.id, "");
    # Telegram refuses an edit that changes nothing ("message is not modified").
    if ($cq.chatId != 0 and $next != $countArg) {
        telegram.editMessageTextWithKeyboard(
            $botArg,
            $cq.chatId,
            $cq.messageId,
            "count: {$next}",
            $rowsArg);
    }
    return $next;
}

def bot as telegram.Bot init telegram.bot($token);
telegram.setMyCommands($bot, [telegram.botCommand("start", "Show the counter")]);
def rows as list of list of telegram.Button init [
    [telegram.inlineButton("+1", "inc"), telegram.inlineButton("Reset", "reset")]
];
def count as int init 0;
def offset as int init 0;
while (true) { # until stopped # lint-disable: L105
    for (def u in telegram.getUpdates($bot, $offset, 30)) {
        $offset = $u.updateId + 1;
        # One failing update (a user who blocked the bot, a deleted message) is
        # reported and skipped; the loop and its offset go on.
        try {
            $count = handle($bot, $u, $count, $rows);
        } catch (e) {
            io.printf("update %d failed (%s): %s\n", $u.updateId, $e.kind, $e.message);
        }
    }
}
