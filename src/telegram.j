# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * A Telegram Bot API client over the `http` client + `json`. Hold a `Bot`
 * (token + API base URL), send messages with `sendMessage` / `sendPhoto` /
 * `sendChatAction`, edit them on a button press (`editMessageTextWithKeyboard`),
 * set the command menu (`setMyCommands`), identify the bot with `getMe`, and
 * receive updates tagged by kind by long polling (`getUpdates`, where the
 * caller advances the `offset` past each processed update) or through a
 * webhook (`setWebhook`, `webhookUpdate` in a `web` route).
 *
 * Needs the default `jennifer` binary (uses `net` via `http`). Every failure
 * throws a `telegram.TelegramError` (kind `"telegram"`), except the generic
 * kinds: a socket failure is `http`'s `net.NetError` (kind `"net"`, its
 * message names the host and port only, the token redacted all the same), a
 * reached cap kind `"limit"`, a deadline `"timeout"`, a connection closed
 * mid-answer `"closed"`, a cancelled task `"cancelled"`. An API error
 * (`{"ok": false, ...}`) carries Telegram's `errorCode` and, under flood
 * control (429), the `retryAfter` seconds to wait. The bot token is a
 * secret belonging to the caller - read it from the environment; never commit
 * it.
 * @module telegram
 * @example
 * import "@deckyard/telegram/" as telegram;
 * def bot as telegram.Bot init telegram.bot("123456:ABC-DEF...");
 * def m as telegram.Message init telegram.sendMessage($bot, 12345678, "hello from Jennifer");
 * def updates as list of telegram.Update init telegram.getUpdates($bot, 0, 30);
 */
use encoding;
use json;
use math;
use strings;
use convert;
use fs;
use lists;
use net;
use path;
use hash;
use regex;
use time;
import "http.j" as http;
import "multipart.j" as multipart;
import "uri.j" as uri;
import "web.j" as web;

# The public Telegram Bot API base (overridable for a self-hosted API server or
# tests via `botWith`).
def const DEFAULT_BASE as string init "https://api.telegram.org";
# Request timeout for the non-polling verbs, in milliseconds.
def const DEFAULT_TIMEOUT_MS as int init 30000;

# The generic error kinds a transport failure keeps (its message gets the
# token redacted): a reached cap, a deadline, a connection closed mid-answer,
# a cancelled task. A socket failure (kind "net") goes through netFailed.
def const GENERIC_KINDS as list of string init ["limit", "timeout", "closed", "cancelled"];

/** The header Telegram sends a webhook's secret token in. */
export def const WEBHOOK_SECRET_HEADER as string init "X-Telegram-Bot-Api-Secret-Token";

# The update kinds whose payload is a message (read into Update.message).
def const MESSAGE_KINDS as list of string init [
    "message",
    "edited_message",
    "channel_post",
    "edited_channel_post"
];

# A webhook secret token: 1-256 of A-Z, a-z, 0-9, _ and - (Bot API).
def const SECRET_TOKEN_PATTERN as string init '^[A-Za-z0-9_-]{1,256}$';

# A bot command: 1-32 of a-z, 0-9 and _ (Bot API).
def const COMMAND_PATTERN as string init '^[a-z0-9_]{1,32}$';

/**
 * A bot: an API token and the API base URL.
 * @field token {string} the bot token from BotFather
 * @field baseUrl {string} the API base URL (no trailing slash)
 */
export def struct Bot {
    token as string,
    baseUrl as string
};

/**
 * A Telegram user (or bot).
 * @field id {int} the user id
 * @field isBot {bool} whether the user is a bot
 * @field firstName {string} the first name
 * @field username {string} the @username ("" if none)
 */
export def struct User {
    id as int,
    isBot as bool,
    firstName as string,
    username as string
};

/**
 * A message (the text-relevant fields).
 * @field messageId {int} the message id
 * @field chatId {int} the chat id the message belongs to
 * @field text {string} the message text ("" for non-text messages)
 * @field date {int} the send date as a Unix timestamp
 * @field from {User} the sender (zero-valued in a channel, where there is none)
 */
export def struct Message {
    messageId as int,
    chatId as int,
    text as string,
    date as int,
    from as User
};

/**
 * One update, tagged by its kind.
 * @field updateId {int} the update id (advance the poll `offset` to this + 1)
 * @field kind {string} the update's payload: "message", "edited_message",
 *        "channel_post", "edited_channel_post", "callback_query", or any other
 *        Bot API update field ("my_chat_member", ...); "" when it has none
 * @field hasMessage {bool} whether this update is a new `message` (kind "message")
 * @field message {Message} the message of the four message kinds (zero-valued otherwise)
 * @field callbackQuery {CallbackQuery} the button press of kind "callback_query"
 *        (zero-valued otherwise)
 */
export def struct Update {
    updateId as int,
    kind as string,
    hasMessage as bool,
    message as Message,
    callbackQuery as CallbackQuery
};

/**
 * One inline-keyboard button. Exactly one action is set: a `url` (opens a link)
 * or a `callbackData` (fires a `callback_query` back to the bot). Build with
 * `urlButton` / `inlineButton` rather than the raw literal.
 * @field text {string} the button label
 * @field url {string} the URL to open ("" when this is a callback button)
 * @field callbackData {string} the callback payload ("" when this is a URL button)
 */
export def struct Button {
    text as string,
    url as string,
    callbackData as string
};

/**
 * An incoming button press (a Telegram `callback_query`). Acknowledge it with
 * `answerCallbackQuery` so the client stops its loading spinner.
 * @field id {string} the callback query id (pass to `answerCallbackQuery`)
 * @field from {User} the user who pressed the button
 * @field data {string} the button's `callbackData` ("" if none)
 * @field messageId {int} the id of the message the button is attached to (0 if absent)
 * @field chatId {int} the chat of that message (0 for a button under an inline-mode message)
 * @field inlineMessageId {string} the inline-mode message's id ("" for a chat message)
 */
export def struct CallbackQuery {
    id as string,
    from as User,
    data as string,
    messageId as int,
    chatId as int,
    inlineMessageId as string
};

/**
 * One entry of the bot's command menu.
 * @field command {string} the command without "/" (1-32 of a-z, 0-9, _)
 * @field description {string} what it does (1-256 characters)
 */
export def struct BotCommand {
    command as string,
    description as string
};

/**
 * The bot's webhook as Telegram reports it (`getWebhookInfo`).
 * @field url {string} the webhook URL, "" when updates are polled
 * @field hasCustomCertificate {bool} whether a self-signed certificate was uploaded
 * @field pendingUpdateCount {int} updates waiting for delivery
 * @field lastErrorDate {int} Unix time of the last delivery error, 0 if none
 * @field lastErrorMessage {string} that error, "" if none
 * @field maxConnections {int} the simultaneous delivery connections allowed
 * @field ipAddress {string} the address Telegram resolved the URL's host to
 */
export def struct WebhookInfo {
    url as string,
    hasCustomCertificate as bool,
    pendingUpdateCount as int,
    lastErrorDate as int,
    lastErrorMessage as string,
    maxConnections as int,
    ipAddress as string
};

/**
 * A failed call or parse. Every error of kind `"telegram"` is one, so its fields
 * are safe to read once the kind matches.
 * @field kind {string} always `"telegram"`
 * @field message {string} `telegram: ` and Telegram's description, or what went wrong
 * @field errorCode {int} Telegram's `error_code` (400, 403, 429, ...); 0 when the failure is not an
 *         API error
 * @field retryAfter {int} under flood control, the seconds to wait before retrying
 *         (`parameters.retry_after`); 0 otherwise
 * @field migrateToChatId {int} when a group became a supergroup, its new chat id
 *         (`parameters.migrate_to_chat_id`); 0 otherwise
 * @field status {int} the HTTP status of the reply; 0 when no reply was read
 * @example
 * try {
 *     telegram.sendMessage($bot, $chat, "hi");
 * } catch (e) {
 *     if ($e.kind == "telegram" and $e.retryAfter > 0) {
 *         time.sleep(time.fromSeconds($e.retryAfter));
 *     } else {
 *         throw $e;
 *     }
 * }
 */
export def struct TelegramError {
    kind as string,
    message as string,
    errorCode as int,
    retryAfter as int,
    migrateToChatId as int,
    status as int
};

func fail(msg as string) {
    failStatus($msg, 0);
}

# transportFailed rethrows an http failure with the token redacted: a
# generic kind (GENERIC_KINDS: http's body cap, a deadline, a connection
# closed mid-answer, a cancelled task) keeps its kind, anything else becomes a
# TelegramError. Two structs never reach it, as `e` is an Error: the callers
# hand kind "net" (net.NetError) to netFailed first, and make kind "http"
# (malformed framing, a bad base URL; an http.HttpError since jennifer 0.31.0)
# a TelegramError themselves.
func transportFailed(e as Error, token as string) {
    if (lists.contains(GENERIC_KINDS, $e.kind)) {
        throw Error{kind: $e.kind, message: "telegram: " + redactToken($e.message, $token)};
    }
    fail(redactToken($e.message, $token));
}

# netFailed rethrows http's net.NetError (a socket failure) with its kind and
# fields intact. Its message names the host and port, never the path that
# holds the token; it is redacted all the same, so no transport error can
# carry the token.
func netFailed(e as net.NetError, token as string) {
    def out as net.NetError init $e;
    $out.message = redactToken($e.message, $token);
    throw $out;
}

# failStatus throws a TelegramError for a reply that is not an API error,
# keeping its HTTP status.
func failStatus(msg as string, status as int) {
    throw TelegramError{
        kind: "telegram",
        message: "telegram: " + $msg,
        errorCode: 0,
        retryAfter: 0,
        migrateToChatId: 0,
        status: $status
    };
}

# malformed rethrows an error caught while reading a response: a telegram
# error as it is, anything else (a json type error) as a telegram one.
func malformed(e as Error) {
    if ($e.kind == "telegram") {
        throw $e;
    }
    fail("malformed response: " + $e.message);
}

/**
 * Redact a bot token from a string (an error message, a log line). The token is
 * a secret that rides in the request URL path (`/bot<TOKEN>/<method>`), so an
 * error carrying the URL would otherwise leak it. Replaces the `bot<TOKEN>` path
 * segment with `bot<redacted>` and any bare token occurrence with `<redacted>`,
 * also where the token's `:` is percent-encoded as `%3A`. Applied to every
 * error message this module rethrows from the HTTP layer.
 * @param s {string} the string to scrub
 * @param token {string} the bot token to remove
 * @return {string} the string with the token removed
 */
export func redactToken(s as string, token as string) as string {
    def out as string init $s;
    if (len($token) == 0) {
        return $out;
    }
    for (def t in [
        $token,
        strings.replace($token, ":", "%3A"),
        strings.replace($token, ":", "%3a")
    ]) {
        $out = strings.replace($out, "bot" + $t, "bot<redacted>");
        $out = strings.replace($out, $t, "<redacted>");
    }
    return $out;
}

# --- clients (exported) -----------------------------------------------------

/**
 * Create a bot against the public Telegram API.
 * @param token {string} the bot token
 * @return {Bot} a ready bot
 */
export func bot(token as string) as Bot {
    return botWith($token, DEFAULT_BASE);
}

/**
 * Create a bot against a specific API base URL (a self-hosted Bot API server,
 * or a test endpoint).
 * @param token {string} the bot token
 * @param baseUrl {string} the API base URL (no trailing slash)
 * @return {Bot} a ready bot
 */
export func botWith(token as string, baseUrl as string) as Bot {
    return Bot{token: $token, baseUrl: $baseUrl};
}

# --- form encoding (private) ------------------------------------------------

# formEncode builds an application/x-www-form-urlencoded body from a string map
# (keys in insertion order), via the shared `uri` module.
func formEncode(params as map of string to string) {
    return uri.buildQuery($params);
}

# --- request core (private) -------------------------------------------------

# checkResponse throws a TelegramError when the API reports `{"ok": false,
# ...}`, with its error_code, the retry_after / migrate_to_chat_id parameters,
# and the reply's HTTP status.
func checkResponse(node as json.Value, status as int) {
    def ok as bool init false;
    try {
        $ok = json.asBool($node, "/ok");
    } catch (e) {
        failStatus("malformed response: " + $e.message, $status);
    }
    if (not $ok) {
        def desc as string init "request failed";
        def code as int init 0;
        def retry as int init 0;
        def migrate as int init 0;
        try {
            if (json.has($node, "/description")) {
                $desc = json.asString($node, "/description");
            }
            if (json.has($node, "/error_code")) {
                $code = json.asInt($node, "/error_code");
            }
            if (json.has($node, "/parameters/retry_after")) {
                $retry = json.asInt($node, "/parameters/retry_after");
            }
            if (json.has($node, "/parameters/migrate_to_chat_id")) {
                $migrate = json.asInt($node, "/parameters/migrate_to_chat_id");
            }
        } catch (e) {
            failStatus("malformed response: " + $e.message, $status);
        }
        throw TelegramError{
            kind: "telegram",
            message: "telegram: " + $desc,
            errorCode: $code,
            retryAfter: $retry,
            migrateToChatId: $migrate,
            status: $status
        };
    }
}

# call POSTs a Bot API method with form params and returns the decoded response
# node (with a verified `ok: true`).
func call(b as Bot, method as string, params as map of string to string, timeoutMs as int) {
    def url as string init $b.baseUrl + "/bot" + $b.token + "/" + $method;
    def headers as map of string to string init {
        "Content-Type": "application/x-www-form-urlencoded"
    };
    # A transport error from the http layer can carry the request URL - and thus
    # the token - in its message. Rethrow it with the token redacted so a leaked
    # log or a caught Error never exposes the secret.
    def raw as http.BytesResponse;
    try {
        $raw = http.sendBytes(
            "POST",
            $url,
            $headers,
            encoding.encode("utf-8", formEncode($params)),
            httpOptions($timeoutMs));
    } catch (e) {
        if ($e.kind == "net") {
            netFailed($e, $b.token);
        }
        if ($e.kind == "http") {
            fail(redactToken($e.message, $b.token));
        }
        transportFailed($e, $b.token);
    }
    def resp as http.Response init textResponse($raw);
    # A proxy error page (502 HTML, auth portal) isn't JSON: decode under a
    # guard and rethrow as a telegram-kind error rather than a raw json one.
    def node as json.Value;
    try {
        $node = json.decode($resp.body);
    } catch (e) {
        # a decoding cap stays kind "limit"
        if ($e.kind == "limit") {
            throw $e;
        }
        failStatus("non-JSON response (HTTP {$resp.status})", $resp.status);
    }
    if (not json.has($node, "/ok")) {
        failStatus("malformed response: missing 'ok' field (HTTP {$resp.status})", $resp.status);
    }
    checkResponse($node, $resp.status);
    return $node;
}

# callMultipart POSTs a `multipart/form-data` body (a file upload) and returns
# the decoded, ok-verified response node. Mirrors `call` but sends a built form
# instead of urlencoded params; the token is redacted from any rethrown
# transport error the same way.
func callMultipart(b as Bot, method as string, form as multipart.Built, timeoutMs as int) {
    def url as string init $b.baseUrl + "/bot" + $b.token + "/" + $method;
    def headers as map of string to string init {"Content-Type": $form.contentType};
    # Send the multipart body as raw bytes so a binary file (a photo, a document)
    # reaches the wire intact - a UTF-8 string round-trip would corrupt it.
    def raw as http.BytesResponse;
    try {
        $raw = http.sendBytes("POST", $url, $headers, $form.body, httpOptions($timeoutMs));
    } catch (e) {
        if ($e.kind == "net") {
            netFailed($e, $b.token);
        }
        if ($e.kind == "http") {
            fail(redactToken($e.message, $b.token));
        }
        transportFailed($e, $b.token);
    }
    def resp as http.Response init textResponse($raw);
    def node as json.Value;
    try {
        $node = json.decode($resp.body);
    } catch (e) {
        # a decoding cap stays kind "limit"
        if ($e.kind == "limit") {
            throw $e;
        }
        failStatus("non-JSON response (HTTP {$resp.status})", $resp.status);
    }
    if (not json.has($node, "/ok")) {
        failStatus("malformed response: missing 'ok' field (HTTP {$resp.status})", $resp.status);
    }
    checkResponse($node, $resp.status);
    return $node;
}

# --- result parsing (private) -----------------------------------------------

# parseUser reads a User object at `base`.
# A field of the wrong JSON type throws a telegram error.
func parseUser(node as json.Value, base as string) {
    requireObject($node, $base);
    def u as User;
    try {
        # id, is_bot and first_name are always present in a Bot API User.
        $u.id = json.asInt($node, $base + "/id");
        $u.isBot = json.asBool($node, $base + "/is_bot");
        $u.firstName = json.asString($node, $base + "/first_name");
        if (json.has($node, $base + "/username")) {
            $u.username = json.asString($node, $base + "/username");
        }
    } catch (e) {
        malformed($e);
    }
    return $u;
}

# parseMessage reads a Message object at `base`.
# A field of the wrong JSON type throws a telegram error.
func parseMessage(node as json.Value, base as string) {
    requireObject($node, $base);
    def m as Message;
    try {
        # message_id, chat and date are always present in a Bot API Message.
        $m.messageId = json.asInt($node, $base + "/message_id");
        $m.chatId = json.asInt($node, $base + "/chat/id");
        $m.date = json.asInt($node, $base + "/date");
        if (json.has($node, $base + "/text")) {
            $m.text = json.asString($node, $base + "/text");
        }
    } catch (e) {
        malformed($e);
    }
    if (json.has($node, $base + "/from")) {
        $m.from = parseUser($node, $base + "/from");
    }
    return $m;
}

# requireObject throws a telegram error unless the value at `ptr` is a JSON
# object: a reply or update whose payload is missing or of another type is
# malformed, not an empty value.
func requireObject(node as json.Value, ptr as string) {
    def t as string init json.typeOf($node, $ptr);
    if ($t != "map") {
        fail("malformed response: {$ptr} is {$t}, not an object");
    }
}

# resultList returns the elements of the `/result` array, one json.Value each.
func resultList(node as json.Value) {
    def out as list of json.Value init [];
    def t as string init json.typeOf($node, "/result");
    if ($t != "list") {
        fail("malformed response: /result is {$t}, not a list");
    }
    try {
        def n as int init json.length($node, "/result");
        for (def i in 0..$n) {
            $out[] = json.get($node, "/result/{$i}");
        }
    } catch (e) {
        malformed($e);
    }
    return $out;
}

# resultBool reads a boolean `/result`.
func resultBool(node as json.Value) {
    def out as bool init false;
    try {
        $out = json.asBool($node, "/result");
    } catch (e) {
        malformed($e);
    }
    return $out;
}

# parseUpdates reads the `/result` array into a list of Update.
func parseUpdates(node as json.Value) {
    def updates as list of Update init [];
    for (def u in resultList($node)) {
        $updates[] = parseUpdate($u);
    }
    return $updates;
}

/**
 * Parse one raw update (an element of `getUpdatesRaw`, or a webhook body) into
 * a tagged `Update`. Pure: no network. `kind` names the update's payload; the
 * four message kinds fill `message`, a button press fills `callbackQuery`, and
 * any other kind is tagged only (read it from the raw JSON).
 * @param update {json.Value} the decoded update object
 * @return {Update} the update id, its kind and its parsed payload
 * @throws {TelegramError} kind "telegram" when `update_id` is missing, the
 *         update is not an object, or a field has the wrong type
 */
export func parseUpdate(update as json.Value) as Update {
    def updateId as int init 0;
    def kind as string init "";
    try {
        $updateId = json.asInt($update, "/update_id");
        for (def k in json.keys($update, "")) {
            if ($k != "update_id" and $kind == "") {
                $kind = $k;
            }
        }
    } catch (e) {
        malformed($e);
    }
    def u as Update;
    $u.updateId = $updateId;
    $u.kind = $kind;
    $u.hasMessage = $kind == "message";
    if (lists.contains(MESSAGE_KINDS, $kind)) {
        $u.message = parseMessage($update, "/" + $kind);
    } elseif ($kind == "callback_query") {
        $u.callbackQuery = parseCallbackQuery($update);
    }
    return $u;
}

/**
 * Parse an incoming update's `callback_query` into a `CallbackQuery`. The
 * `update` is the raw decoded JSON of one update object (a `json.Value`). Pure:
 * no network. Reads `/callback_query/{id,from,data,message/message_id,
 * message/chat/id,inline_message_id}`; a field
 * that is absent lands as its zero value, and a field present but of the wrong
 * JSON type raises a `telegram` error (rather than a raw `json` one), so callers
 * catch malformed updates by the module's own error kind.
 * @param update {json.Value} the decoded update object
 * @return {CallbackQuery} the parsed callback query (zero-valued fields when absent)
 * @throws {TelegramError} kind "telegram" when a present sub-field has the wrong type
 */
export func parseCallbackQuery(update as json.Value) as CallbackQuery {
    def base as string init "/callback_query";
    def q as CallbackQuery;
    if (not json.has($update, $base)) {
        return $q;
    }
    requireObject($update, $base);
    # Wrap the field reads so a wrong-typed field surfaces as a telegram error,
    # matching how the request path wraps a json.decode failure.
    try {
        # id and from are always present in a Bot API CallbackQuery.
        $q.id = json.asString($update, $base + "/id");
        if (json.has($update, $base + "/data")) {
            $q.data = json.asString($update, $base + "/data");
        }
        if (json.has($update, $base + "/message/message_id")) {
            $q.messageId = json.asInt($update, $base + "/message/message_id");
        }
        if (json.has($update, $base + "/message/chat/id")) {
            $q.chatId = json.asInt($update, $base + "/message/chat/id");
        }
        if (json.has($update, $base + "/inline_message_id")) {
            $q.inlineMessageId = json.asString($update, $base + "/inline_message_id");
        }
    } catch (e) {
        if ($e.kind == "telegram") {
            throw $e;
        }
        fail("parseCallbackQuery: malformed callback_query: " + $e.message);
    }
    $q.from = parseUser($update, $base + "/from");
    return $q;
}

# --- inline keyboards (exported) --------------------------------------------

/**
 * A URL button: pressing it opens `url` in the client.
 * @param text {string} the button label
 * @param url {string} the URL to open
 * @return {Button} the button
 */
export func urlButton(text as string, url as string) as Button {
    def b as Button init Button{text: $text, url: $url, callbackData: ""};
    ensureButton($b);
    return $b;
}

/**
 * A callback button: pressing it sends a `callback_query` carrying
 * `callbackData` back to the bot (observe it via `getUpdates` +
 * `parseCallbackQuery`, ack it with `answerCallbackQuery`).
 * @param text {string} the button label
 * @param callbackData {string} the callback payload (<= 64 bytes)
 * @return {Button} the button
 */
export func inlineButton(text as string, callbackData as string) as Button {
    def b as Button init Button{text: $text, url: "", callbackData: $callbackData};
    ensureButton($b);
    return $b;
}

# ensureButton checks a button against the Bot API's rules: a label, and
# exactly one action, a URL or 1-64 bytes of callback data.
func ensureButton(b as Button) {
    if ($b.text == "") {
        fail("a button needs a label");
    }
    if (($b.url == "") == ($b.callbackData == "")) {
        fail("the button \"{$b.text}\" needs exactly one of a url and callback data");
    }
    def n as int init len(encoding.encode("utf-8", $b.callbackData));
    if ($n > 64) {
        fail("the callback data of \"{$b.text}\" is {$n} bytes, over Telegram's 64");
    }
}

/**
 * Render an inline-keyboard `reply_markup` to its JSON string. `rows` is a list
 * of rows, each row a list of `Button`s. Pure - the exact JSON `sendMessageWith`
 * variants attach as the `reply_markup` form parameter. A URL button emits
 * `{"text":...,"url":...}`; a callback button `{"text":...,"callback_data":...}`.
 * @param rows {list of list of Button} the keyboard rows
 * @return {string} the `reply_markup` JSON (a `{"inline_keyboard":[...]}` object)
 * @throws {TelegramError} kind "telegram" on a button without a label, without
 *         exactly one action, or with callback data over 64 bytes
 */
export func renderInlineKeyboard(rows as list of list of Button) as string {
    def markup as json.Value init json.map();
    $markup = json.set($markup, "/inline_keyboard", json.list());
    def r as int init 0;
    for (def row in $rows) {
        $markup = json.append($markup, "/inline_keyboard", json.list());
        def rowPtr as string init "/inline_keyboard/{$r}";
        for (def btn in $row) {
            # A Button literal skips urlButton / inlineButton: check it here too.
            ensureButton($btn);
            def b as json.Value init json.map();
            $b = json.set($b, "/text", $btn.text);
            if (len($btn.url) > 0) {
                $b = json.set($b, "/url", $btn.url);
            } else {
                $b = json.set($b, "/callback_data", $btn.callbackData);
            }
            $markup = json.append($markup, $rowPtr, $b);
        }
        $r = $r + 1;
    }
    return json.encode($markup);
}

# --- multipart upload builders (exported) -----------------------------------

/**
 * Assemble the `multipart/form-data` parts for a file upload: a `chat_id` field
 * plus the file itself under `field` (`"photo"` for `sendPhoto`, `"document"`
 * for `sendDocument`). Pure - takes the file bytes, so it is testable with no
 * disk or network. Feed the result's `contentType` / `body` to the API POST.
 * @param field {string} the file's form-field name ("photo" or "document")
 * @param chatId {int} the target chat id
 * @param filename {string} the file name reported to Telegram
 * @param contentType {string} the file's MIME type ("" lets Telegram sniff)
 * @param data {bytes} the file content
 * @return {multipart.Built} the built form (Content-Type header + body)
 */
export func buildUpload(
    field as string,
    chatId as int,
    filename as string,
    contentType as string,
    data as bytes) as multipart.Built {
    def parts as list of multipart.Part init [
        multipart.field("chat_id", convert.toString($chatId)),
        multipart.file($field, $filename, $contentType, $data)
    ];
    return multipart.build($parts);
}

# --- API methods (exported) -------------------------------------------------

/**
 * Fetch the bot's own identity (a good connectivity / token check).
 * @param b {Bot} the bot
 * @return {User} the bot user
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func getMe(b as Bot) as User {
    def params as map of string to string init {};
    return parseUser(call($b, "getMe", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Send a text message to a chat.
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param text {string} the message text
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func sendMessage(b as Bot, chatId as int, text as string) as Message {
    ensureText($text);
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["text"] = $text;
    return parseMessage(call($b, "sendMessage", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Send a text message with a parse mode ("Markdown", "MarkdownV2", "HTML", or
 * "" for plain).
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param text {string} the message text
 * @param parseMode {string} the parse mode
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func sendMessageWith(
    b as Bot,
    chatId as int,
    text as string,
    parseMode as string) as Message {
    ensureText($text);
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["text"] = $text;
    if (len($parseMode) > 0) {
        $params["parse_mode"] = $parseMode;
    }
    return parseMessage(call($b, "sendMessage", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Send a photo by URL (or file id) with an optional caption.
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param photo {string} a photo URL or a Telegram file id
 * @param caption {string} the caption ("" for none)
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func sendPhoto(b as Bot, chatId as int, photo as string, caption as string) as Message {
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["photo"] = $photo;
    if (len($caption) > 0) {
        $params["caption"] = $caption;
    }
    return parseMessage(call($b, "sendPhoto", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Send a chat action (e.g. "typing", "upload_photo") to show activity.
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param action {string} the action
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func sendChatAction(b as Bot, chatId as int, action as string) as bool {
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["action"] = $action;
    return resultBool(call($b, "sendChatAction", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Send a text message with an inline keyboard attached. `rows` is a list of
 * button rows (see `urlButton` / `inlineButton`); it is rendered to the
 * `reply_markup` form parameter via `renderInlineKeyboard`.
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param text {string} the message text
 * @param rows {list of list of Button} the inline-keyboard rows
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func sendMessageWithKeyboard(
    b as Bot,
    chatId as int,
    text as string,
    rows as list of list of Button) as Message {
    ensureText($text);
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["text"] = $text;
    $params["reply_markup"] = renderInlineKeyboard($rows);
    return parseMessage(call($b, "sendMessage", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Acknowledge a button press (`answerCallbackQuery`). Stops the client's loading
 * spinner; the optional `text` shows a brief notification to the user.
 * @param b {Bot} the bot
 * @param callbackId {string} the `CallbackQuery.id` to answer
 * @param text {string} a short notification ("" for none)
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func answerCallbackQuery(b as Bot, callbackId as string, text as string) as bool {
    if ($callbackId == "") {
        fail("answerCallbackQuery needs the CallbackQuery.id");
    }
    def n as int init len(strings.chars($text));
    if ($n > 200) {
        fail("a callback answer is at most 200 characters, got {$n}");
    }
    def params as map of string to string init {};
    $params["callback_query_id"] = $callbackId;
    if (len($text) > 0) {
        $params["text"] = $text;
    }
    return resultBool(call($b, "answerCallbackQuery", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Upload a photo from a local file path via `multipart/form-data`. Reads the
 * file with `fs.readBytes`, names the part from the path's basename, and POSTs
 * it as `sendPhoto`. The complement to `sendPhoto`, which takes a URL or file
 * id. `contentType` may be "" to let Telegram sniff the format.
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param filePath {string} the local file path
 * @param contentType {string} the file's MIME type ("" to let Telegram sniff)
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error (token-redacted)
 */
export func sendPhotoFile(
    b as Bot,
    chatId as int,
    filePath as string,
    contentType as string) as Message {
    def data as bytes init fs.readBytes($filePath);
    def form as multipart.Built init buildUpload(
        "photo",
        $chatId,
        path.base($filePath),
        $contentType,
        $data);
    def node as json.Value init callMultipart($b, "sendPhoto", $form, DEFAULT_TIMEOUT_MS);
    return parseMessage($node, "/result");
}

/**
 * Upload a document from a local file path via `multipart/form-data`. Like
 * `sendPhotoFile` but under the `document` field (any file type).
 * @param b {Bot} the bot
 * @param chatId {int} the target chat id
 * @param filePath {string} the local file path
 * @param contentType {string} the file's MIME type ("" to let Telegram sniff)
 * @return {Message} the sent message
 * @throws {TelegramError} kind "telegram" on an API error (token-redacted)
 */
export func sendDocumentFile(
    b as Bot,
    chatId as int,
    filePath as string,
    contentType as string) as Message {
    def data as bytes init fs.readBytes($filePath);
    def form as multipart.Built init buildUpload(
        "document",
        $chatId,
        path.base($filePath),
        $contentType,
        $data);
    def node as json.Value init callMultipart($b, "sendDocument", $form, DEFAULT_TIMEOUT_MS);
    return parseMessage($node, "/result");
}

/**
 * Long-poll for updates. Pass `offset` as the last processed `updateId + 1` (0
 * for the first call) and `timeoutSec` as the long-poll wait in seconds; the HTTP
 * read is bounded a few seconds beyond that. Every update comes back tagged by
 * its `kind`: messages and edits carry `message`, a button press
 * `callbackQuery`; other kinds are tagged only (`getUpdatesRaw` has their JSON).
 * @param b {Bot} the bot
 * @param offset {int} the first update id to fetch (last processed + 1)
 * @param timeoutSec {int} the long-poll timeout in seconds
 * @return {list of Update} the pending updates (empty when none arrived)
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func getUpdates(b as Bot, offset as int, timeoutSec as int) as list of Update {
    ensurePollTimeout($timeoutSec);
    def params as map of string to string init {};
    $params["offset"] = convert.toString($offset);
    $params["timeout"] = convert.toString($timeoutSec);
    return parseUpdates(call($b, "getUpdates", $params, ($timeoutSec + 5) * 1000));
}

/**
 * Long-poll for updates like `getUpdates`, but return each update as its raw
 * decoded JSON, so every kind is visible: read it with `parseUpdate` and
 * `parseCallbackQuery`, or with `json` for anything else.
 * @param b {Bot} the bot
 * @param offset {int} the first update id to fetch (last processed + 1)
 * @param timeoutSec {int} the long-poll timeout in seconds
 * @return {list of json.Value} the pending updates, one decoded object each
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func getUpdatesRaw(b as Bot, offset as int, timeoutSec as int) as list of json.Value {
    ensurePollTimeout($timeoutSec);
    def params as map of string to string init {};
    $params["offset"] = convert.toString($offset);
    $params["timeout"] = convert.toString($timeoutSec);
    return resultList(call($b, "getUpdates", $params, ($timeoutSec + 5) * 1000));
}

# --- editing messages (exported) -------------------------------------------

/**
 * Replace the text of a message the bot sent. Telegram drops the message's
 * inline keyboard unless one is sent along: use `editMessageTextWithKeyboard`
 * to keep or change it.
 * @param b {Bot} the bot
 * @param chatId {int} the chat of the message
 * @param messageId {int} the message (`Message.messageId`, `CallbackQuery.messageId`)
 * @param text {string} the new text, not empty
 * @return {Message} the edited message
 * @throws {TelegramError} kind "telegram" on an empty text, a message id below
 *         1 (nothing sent), or an API error
 */
export func editMessageText(b as Bot, chatId as int, messageId as int, text as string) as Message {
    return parseMessage(
        call($b, "editMessageText", editParams($chatId, $messageId, $text), DEFAULT_TIMEOUT_MS),
        "/result");
}

/**
 * Replace the text of a message and its inline keyboard in one call; the
 * usual answer to a button press.
 * @param b {Bot} the bot
 * @param chatId {int} the chat of the message
 * @param messageId {int} the message
 * @param text {string} the new text, not empty
 * @param rows {list of list of Button} the new keyboard ([] removes it)
 * @return {Message} the edited message
 * @throws {TelegramError} kind "telegram" as `editMessageText`
 */
export func editMessageTextWithKeyboard(
    b as Bot,
    chatId as int,
    messageId as int,
    text as string,
    rows as list of list of Button) as Message {
    def params as map of string to string init editParams($chatId, $messageId, $text);
    $params["reply_markup"] = renderInlineKeyboard($rows);
    return parseMessage(call($b, "editMessageText", $params, DEFAULT_TIMEOUT_MS), "/result");
}

/**
 * Replace only the inline keyboard of a message.
 * @param b {Bot} the bot
 * @param chatId {int} the chat of the message
 * @param messageId {int} the message
 * @param rows {list of list of Button} the new keyboard ([] removes it)
 * @return {Message} the edited message
 * @throws {TelegramError} kind "telegram" on a message id below 1 (nothing
 *         sent) or an API error
 */
export func editMessageReplyMarkup(
    b as Bot,
    chatId as int,
    messageId as int,
    rows as list of list of Button) as Message {
    ensureMessageId($messageId);
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["message_id"] = convert.toString($messageId);
    $params["reply_markup"] = renderInlineKeyboard($rows);
    return parseMessage(call($b, "editMessageReplyMarkup", $params, DEFAULT_TIMEOUT_MS), "/result");
}

# editParams are the chat, message and text of an editMessageText call.
func editParams(chatId as int, messageId as int, text as string) {
    ensureMessageId($messageId);
    ensureText($text);
    def params as map of string to string init {};
    $params["chat_id"] = convert.toString($chatId);
    $params["message_id"] = convert.toString($messageId);
    $params["text"] = $text;
    return $params;
}

# ensureText refuses an empty message text, which Telegram refuses too.
func ensureText(text as string) {
    if ($text == "") {
        fail("the message text must not be empty");
    }
}

# ensureMessageId refuses an id no message has.
func ensureMessageId(messageId as int) {
    if ($messageId < 1) {
        fail("the message id must be at least 1, got {$messageId}");
    }
}

# --- the command menu (exported) --------------------------------------------

/**
 * A command menu entry, checked: `command` without the leading "/", 1-32 of
 * a-z, 0-9 and _; `description` 1-256 characters.
 * @param command {string} the command ("start", "help")
 * @param description {string} what it does
 * @return {BotCommand} the entry
 * @throws {TelegramError} kind "telegram" on a malformed command or description
 */
export func botCommand(command as string, description as string) as BotCommand {
    ensureCommand(BotCommand{command: $command, description: $description});
    return BotCommand{command: $command, description: $description};
}

/**
 * Set the bot's command menu (the list a user sees after typing "/"), for
 * every chat and language. Every entry is checked before anything is sent.
 * @param b {Bot} the bot
 * @param commands {list of BotCommand} the menu, in display order (at most 100)
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on a malformed entry, a command
 *         listed twice, more than 100 entries, or an API error
 */
export func setMyCommands(b as Bot, commands as list of BotCommand) as bool {
    if (len($commands) > 100) {
        fail("a command menu holds at most 100 commands, got {len($commands)}");
    }
    def seen as list of string init [];
    def menu as json.Value init json.list();
    for (def cmd in $commands) {
        ensureCommand($cmd);
        if (lists.contains($seen, $cmd.command)) {
            fail("the command \"{$cmd.command}\" is listed twice");
        }
        $seen[] = $cmd.command;
        def entry as json.Value init json.map();
        $entry = json.set($entry, "/command", $cmd.command);
        $entry = json.set($entry, "/description", $cmd.description);
        $menu = json.append($menu, "", $entry);
    }
    def params as map of string to string init {};
    $params["commands"] = json.encode($menu);
    return resultBool(call($b, "setMyCommands", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Remove the bot's command menu (for every chat and language).
 * @param b {Bot} the bot
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func deleteMyCommands(b as Bot) as bool {
    def params as map of string to string init {};
    return resultBool(call($b, "deleteMyCommands", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Read the bot's command menu (for every chat and language).
 * @param b {Bot} the bot
 * @return {list of BotCommand} the menu, in display order
 * @throws {TelegramError} kind "telegram" on an API error or a malformed reply
 */
export func getMyCommands(b as Bot) as list of BotCommand {
    def params as map of string to string init {};
    def out as list of BotCommand init [];
    for (def entry in resultList(call($b, "getMyCommands", $params, DEFAULT_TIMEOUT_MS))) {
        try {
            $out[] = BotCommand{
                command: json.asString($entry, "/command"),
                description: json.asString($entry, "/description")
            };
        } catch (e) {
            malformed($e);
        }
    }
    return $out;
}

# ensureCommand checks a menu entry against the Bot API's rules.
func ensureCommand(cmd as BotCommand) {
    if (not regex.matches(COMMAND_PATTERN, $cmd.command)) {
        fail("the command \"{$cmd.command}\" must be 1-32 of a-z, 0-9 and _, without the /");
    }
    def n as int init len(strings.chars($cmd.description));
    if ($n < 1 or $n > 256) {
        fail("the description of /{$cmd.command} must be 1-256 characters, got {$n}");
    }
}

# --- webhooks (exported) ----------------------------------------------------

/**
 * Have Telegram deliver updates to an HTTPS URL instead of `getUpdates`.
 * Telegram sends `secretToken` in the `X-Telegram-Bot-Api-Secret-Token`
 * header of every delivery; `webhookUpdate` / `parseWebhook` refuse a request
 * without it, so anyone else posting to the URL is turned away.
 * @param b {Bot} the bot
 * @param url {string} the https:// URL Telegram posts updates to
 * @param secretToken {string} 1-256 of A-Z, a-z, 0-9, _ and -
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on a URL that is not https://, a
 *         malformed secret token (nothing sent), or an API error
 */
export func setWebhook(b as Bot, url as string, secretToken as string) as bool {
    if (not strings.startsWith(strings.lower($url), "https://") or len($url) <= 8 or
        strings.contains($url, " ")) {
        fail("the webhook URL must be an https:// URL");
    }
    ensureSecretToken($secretToken);
    def params as map of string to string init {};
    $params["url"] = $url;
    $params["secret_token"] = $secretToken;
    return resultBool(call($b, "setWebhook", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Stop webhook delivery, so `getUpdates` works again.
 * @param b {Bot} the bot
 * @param dropPendingUpdates {bool} discard the updates not delivered yet
 * @return {bool} true on success
 * @throws {TelegramError} kind "telegram" on an API error
 */
export func deleteWebhook(b as Bot, dropPendingUpdates as bool) as bool {
    def params as map of string to string init {};
    if ($dropPendingUpdates) {
        $params["drop_pending_updates"] = "true";
    }
    return resultBool(call($b, "deleteWebhook", $params, DEFAULT_TIMEOUT_MS));
}

/**
 * Read the bot's webhook state: its URL ("" while polling), pending updates
 * and the last delivery error.
 * @param b {Bot} the bot
 * @return {WebhookInfo} the state
 * @throws {TelegramError} kind "telegram" on an API error or a malformed reply
 */
export func getWebhookInfo(b as Bot) as WebhookInfo {
    def params as map of string to string init {};
    def node as json.Value init call($b, "getWebhookInfo", $params, DEFAULT_TIMEOUT_MS);
    def info as WebhookInfo;
    try {
        $info.url = optString($node, "/result/url");
        $info.hasCustomCertificate = json.has($node, "/result/has_custom_certificate") and
            json.asBool($node, "/result/has_custom_certificate");
        $info.pendingUpdateCount = optInt($node, "/result/pending_update_count");
        $info.lastErrorDate = optInt($node, "/result/last_error_date");
        $info.lastErrorMessage = optString($node, "/result/last_error_message");
        $info.maxConnections = optInt($node, "/result/max_connections");
        $info.ipAddress = optString($node, "/result/ip_address");
    } catch (e) {
        malformed($e);
    }
    return $info;
}

/**
 * Check and parse one webhook delivery. Pure: no network. The secret token is
 * compared in constant time before the body is read, so a request without the
 * right token never reaches the JSON parser.
 * @param secretHeader {string} the request's `X-Telegram-Bot-Api-Secret-Token` value
 * @param body {string} the request body
 * @param secretToken {string} the token given to `setWebhook`
 * @return {Update} the delivered update, tagged by kind
 * @throws {TelegramError} kind "telegram": status 401 for a missing or wrong
 *         token, status 400 for a body that is not an update
 */
export func parseWebhook(secretHeader as string, body as string, secretToken as string) as Update {
    checkSecret($secretHeader, $secretToken);
    return webhookUpdateOf($body);
}

# webhookUpdateOf parses a delivery whose secret token was checked: a body
# that is not an update is a telegram error with status 400.
func webhookUpdateOf(body as string) {
    def node as json.Value;
    try {
        $node = json.decode($body);
    } catch (e) {
        if ($e.kind == "limit") {
            throw $e;
        }
        failStatus("webhook body is not JSON", 400);
    }
    def u as Update;
    try {
        $u = parseUpdate($node);
    } catch (e) {
        if ($e.kind != "telegram") {
            throw $e;
        }
        failStatus("webhook body is not an update: " + $e.message, 400);
    }
    return $u;
}

/**
 * The update a `web` route received from Telegram's webhook: checks the
 * secret token header, then parses the body. A request without the right
 * token is answered 401 and a body that is not an update 400 (a
 * `web.WebError`), so a handler is just
 * `def u as telegram.Update init telegram.webhookUpdate($ctx, $secret);`.
 * @param ctx {web.Context} the request
 * @param secretToken {string} the token given to `setWebhook`
 * @return {Update} the delivered update
 * @throws {web.WebError} kind "web" with status 401 or 400 for a refused request;
 *         kind "limit" for a body past `json`'s caps
 */
export func webhookUpdate(ctx as web.Context, secretToken as string) as Update {
    def header as string init web.header($ctx, WEBHOOK_SECRET_HEADER);
    def u as Update;
    try {
        # The token first: the body of a request without it is never read.
        checkSecret($header, $secretToken);
        $u = webhookUpdateOf(webhookBody(web.body($ctx)));
    } catch (e) {
        if ($e.kind != "telegram") {
            throw $e;
        }
        def status as int init 400;
        if ($e.status == 401) {
            $status = 401;
        }
        throw web.WebError{kind: "web", message: $e.message, status: $status};
    }
    return $u;
}

# checkSecret compares a delivery's secret token header with the bot's in
# constant time. The SHA-256 digests are compared, not the strings: their
# lengths are equal, so the timing does not tell the secret's length either.
func checkSecret(secretHeader as string, secretToken as string) {
    ensureSecretToken($secretToken);
    if (not hash.equal(
        hash.compute("sha256", encoding.encode("utf-8", $secretHeader)),
        hash.compute("sha256", encoding.encode("utf-8", $secretToken)))) {
        failStatus("webhook request without the right secret token", 401);
    }
}

# webhookBody is a webhook request body as text; one that is not UTF-8 is a
# telegram error with status 400.
func webhookBody(raw as bytes) {
    def text as string init "";
    try {
        $text = encoding.decode("utf-8", $raw);
    } catch (e) {
        failStatus("webhook body is not UTF-8", 400);
    }
    return $text;
}

# ensureSecretToken checks a webhook secret token against the Bot API's rules;
# an empty one would accept every request.
func ensureSecretToken(token as string) {
    if (not regex.matches(SECRET_TOKEN_PATTERN, $token)) {
        fail("the webhook secret token must be 1-256 of A-Z, a-z, 0-9, _ and -");
    }
}

# optString reads an optional string field.
func optString(node as json.Value, ptr as string) {
    if (json.has($node, $ptr)) {
        return json.asString($node, $ptr);
    }
    return "";
}

# optInt reads an optional int field.
func optInt(node as json.Value, ptr as string) {
    if (json.has($node, $ptr)) {
        return json.asInt($node, $ptr);
    }
    return 0;
}

# --- flood control (exported) -----------------------------------------------

/**
 * Wait out a flood-control error (429): sleep its `retryAfter` seconds and
 * return true, so the caller retries; return false at once when the error
 * asks for no wait or a longer one than `maxWaitSec`, so the caller gives up.
 * @param e {TelegramError} the caught error (kind "telegram")
 * @param maxWaitSec {int} the longest wait worth it, in seconds
 * @return {bool} true after waiting, false when the caller should not retry
 * @throws {TelegramError} kind "telegram" on a negative `maxWaitSec`
 * @example
 * while (true) {
 *     try {
 *         telegram.sendMessage($bot, $chat, "hi");
 *         break;
 *     } catch (e) {
 *         if ($e.kind != "telegram" or not telegram.waitForRetry($e, 60)) {
 *             throw $e;
 *         }
 *     }
 * }
 */
export func waitForRetry(e as TelegramError, maxWaitSec as int) as bool {
    if ($maxWaitSec < 0) {
        fail("the longest wait must not be negative, got {$maxWaitSec}");
    }
    if ($e.retryAfter <= 0 or $e.retryAfter > $maxWaitSec) {
        return false;
    }
    time.sleep(time.fromSeconds($e.retryAfter));
    return true;
}

# The longest long poll accepted, in seconds; Telegram itself holds a poll
# for at most about 50.
def const MAX_POLL_SECONDS as int init 3600;

# ensurePollTimeout refuses a long-poll timeout the read deadline cannot be
# derived from: a negative one, or one past MAX_POLL_SECONDS.
func ensurePollTimeout(timeoutSec as int) {
    if ($timeoutSec < 0 or $timeoutSec > MAX_POLL_SECONDS) {
        fail("the long-poll timeout must be 0 to {MAX_POLL_SECONDS} seconds, got {$timeoutSec}");
    }
}

# httpOptions is the http.Options a positional timeout stands for: 0 means no
# idle timeout, as it did for the positional calls; the body cap is the default.
func httpOptions(timeoutMs as int) {
    def o as http.Options;
    $o.timeoutMs = $timeoutMs;
    if ($timeoutMs == 0) {
        $o.timeoutMs = math.MAX_INT;
    }
    return $o;
}

# textResponse is a byte response with its body decoded as UTF-8; a body that
# is not valid UTF-8 (a proxy's error page) is a TelegramError with the status.
func textResponse(r as http.BytesResponse) {
    def body as string;
    try {
        $body = encoding.decode("utf-8", $r.body);
    } catch (e) {
        failStatus("response is not UTF-8 text (HTTP {$r.status})", $r.status);
    }
    return http.Response{
        status: $r.status,
        statusText: $r.statusText,
        headers: $r.headers,
        body: $body
    };
}
