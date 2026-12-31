# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * White-box tests for telegram: jennifer test src/telegram_test.j
 *
 * Form encoding, response parsing, keyboards and uploads are tested directly.
 * The API calls go to an `httpd` server on a loopback port (through `botWith`),
 * which answers one request with a canned Bot API reply and hands back what it
 * received.
 */
use encoding;
use httpd;
use maps;
use os;
use task;
use testing;

def const TOKEN as string init "123456:TESTTOKEN";

/** One request as the fake server saw it. */
def struct Seen {
    method as string,
    path as string,
    contentType as string,
    body as bytes
};

/**
 * Answer one request with `reply` and status 200.
 *
 * @param srv {httpd.Server} the listening server
 * @param reply {string} the JSON body to answer with
 * @return {Seen} the request
 */
func answerOne(srv as httpd.Server, reply as string) {
    def req as httpd.Request init httpd.accept($srv);
    def seen as Seen init Seen{
        method: httpd.method($req),
        path: httpd.path($req),
        contentType: httpd.header($req, "Content-Type"),
        body: httpd.body($req)
    };
    httpd.respond($req, 200, $reply);
    return $seen;
}

/**
 * The form fields of a seen request.
 *
 * @param seen {Seen} the request
 * @return {map of string to string} the decoded form
 */
func formOf(seen as Seen) {
    return uri.parseQuery(encoding.decode("utf-8", $seen.body));
}

/**
 * A bot pointed at a loopback server.
 *
 * @param srv {httpd.Server} the listening server
 * @return {Bot} the bot
 */
func localBot(srv as httpd.Server) {
    return botWith(TOKEN, "http://" + httpd.address($srv));
}

func testFormEncode() {
    def p as map of string to string init {};
    $p["chat_id"] = "12345";
    $p["text"] = "hi there & <ok>";
    testing.assertEqual(formEncode($p), "chat_id=12345&text=hi+there+%26+%3Cok%3E");
}

func testCheckResponseThrowsOnError() {
    def node as json.Value init json.decode('{"ok":false,"error_code":401,' +
        '"description":"Unauthorized"}');
    def threw as bool init false;
    try {
        checkResponse($node, 401);
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "telegram");
        testing.assertEqual($e.errorCode, 401);
        testing.assertEqual($e.status, 401);
        testing.assertEqual($e.retryAfter, 0);
        testing.assertEqual($e.message, "telegram: Unauthorized");
    }
    testing.assertTrue($threw);
}

# Flood control and a migrated group carry their parameters into the error.
func testApiErrorsCarryTheirParameters() {
    try {
        checkResponse(
            json.decode('{"ok":false,"error_code":429,' +
                '"description":"Too Many Requests: retry after 35",' +
                '"parameters":{"retry_after":35}}'),
            429);
        throw Error{kind: "missed", message: "a 429"};
    } catch (e) {
        testing.assertEqual($e.errorCode, 429);
        testing.assertEqual($e.retryAfter, 35);
    }
    try {
        checkResponse(
            json.decode('{"ok":false,"error_code":400,' +
                '"description":"Bad Request: group chat was upgraded",' +
                '"parameters":{"migrate_to_chat_id":-1001234567890}}'),
            400);
        throw Error{kind: "missed", message: "a migrated group"};
    } catch (e) {
        testing.assertEqual($e.migrateToChatId, -1001234567890);
    }
    try {
        fail("local");
    } catch (e) {
        testing.assertEqual($e.errorCode, 0);
        testing.assertEqual($e.status, 0);
    }
}

func testCheckResponseOkPasses() {
    checkResponse(json.decode('{"ok":true,"result":{}}'), 200);
    testing.assertTrue(true);
}

func testParseMessage() {
    def node as json.Value init json.decode('{"result":{"message_id":42,"chat":{"id":-1001,' +
        '"type":"group"},"date":1700000000,"text":"hello"}}');
    def m as Message init parseMessage($node, "/result");
    testing.assertEqual($m.messageId, 42);
    testing.assertEqual($m.chatId, -1001);
    testing.assertEqual($m.text, "hello");
    testing.assertEqual($m.date, 1700000000);
}

func testParseUser() {
    def node as json.Value init json.decode('{"result":{"id":777,"is_bot":true,' +
        '"first_name":"Botty","username":"botty_bot"}}');
    def u as User init parseUser($node, "/result");
    testing.assertEqual($u.id, 777);
    testing.assertTrue($u.isBot);
    testing.assertEqual($u.firstName, "Botty");
    testing.assertEqual($u.username, "botty_bot");
}

func testParseUpdates() {
    def body as string init '{"ok":true,"result":[' +
        '{"update_id":100,"message":{"message_id":1,"chat":{"id":5},"date":1,"text":"first"}},' +
        '{"update_id":101,"edited_message":{"message_id":2,"chat":{"id":5},"date":1}}]}';
    def us as list of Update init parseUpdates(json.decode($body));
    testing.assertEqual(len($us), 2);
    testing.assertEqual($us[0].updateId, 100);
    testing.assertTrue($us[0].hasMessage);
    testing.assertEqual($us[0].message.text, "first");
    testing.assertEqual($us[1].updateId, 101);
    testing.assertTrue(not $us[1].hasMessage);
}

func testParseUpdatesEmpty() {
    def us as list of Update init parseUpdates(json.decode('{"ok":true,"result":[]}'));
    testing.assertEqual(len($us), 0);
}

func testRenderInlineKeyboard() {
    def rows as list of list of Button init [
        [urlButton("Open", "https://example.org"), inlineButton("Ping", "ping")],
        [inlineButton("Close", "close")]
    ];
    testing.assertEqual(
        renderInlineKeyboard($rows),
        '{"inline_keyboard":[[{"text":"Open","url":"https://example.org"},' +
            '{"text":"Ping","callback_data":"ping"}],' +
            '[{"text":"Close","callback_data":"close"}]]}');
}

func testRenderInlineKeyboardEmpty() {
    def rows as list of list of Button init [];
    testing.assertEqual(renderInlineKeyboard($rows), '{"inline_keyboard":[]}');
}

func testParseCallbackQuery() {
    def body as string init '{"update_id":200,"callback_query":{' +
        "\"id\":\"cbq-99\"," +
        '"from":{"id":42,"is_bot":false,"first_name":"Ada","username":"ada"},' +
        '"message":{"message_id":7,"chat":{"id":5},"date":1,"text":"pick"},' +
        '"data":"ping"}}';
    def cq as CallbackQuery init parseCallbackQuery(json.decode($body));
    testing.assertEqual($cq.id, "cbq-99");
    testing.assertEqual($cq.data, "ping");
    testing.assertEqual($cq.from.id, 42);
    testing.assertEqual($cq.from.username, "ada");
    testing.assertEqual($cq.messageId, 7);
}

func testParseCallbackQueryAbsent() {
    def cq as CallbackQuery init parseCallbackQuery(json.decode('{"update_id":201}'));
    testing.assertEqual($cq.id, "");
    testing.assertEqual($cq.data, "");
    testing.assertEqual($cq.messageId, 0);
}

func testBuildUpload() {
    def data as bytes init encoding.encode("utf-8", "PNGDATA");
    def form as multipart.Built init buildUpload("photo", -1001, "pic.png", "image/png", $data);
    testing.assertTrue(strings.contains($form.contentType, "multipart/form-data; boundary="));
    # Round-trip the built body back through multipart.parse to assert its shape.
    def parts as list of multipart.Part init multipart.parse($form.contentType, $form.body);
    testing.assertEqual(len($parts), 2);
    testing.assertEqual($parts[0].name, "chat_id");
    testing.assertEqual(multipart.text($parts[0]), "-1001");
    testing.assertEqual($parts[1].name, "photo");
    testing.assertEqual($parts[1].filename, "pic.png");
    testing.assertEqual($parts[1].contentType, "image/png");
    testing.assertEqual(multipart.text($parts[1]), "PNGDATA");
}

func testRedactToken() {
    def token as string init "123456:ABC-secretpart";
    def msg as string init "http: POST https://api.telegram.org/bot" + $token +
        "/sendMessage read timed out";
    def red as string init redactToken($msg, $token);
    testing.assertTrue(not strings.contains($red, $token));
    testing.assertTrue(not strings.contains($red, "secretpart"));
    testing.assertTrue(strings.contains($red, "bot<redacted>"));
}

func testGetMe() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"id":1,"is_bot":true,"first_name":"Bot","username":"testbot"}}');
    };
    def me as User init getMe(localBot($srv));
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.method, "POST");
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/getMe");
    testing.assertEqual($me.username, "testbot");
    testing.assertTrue($me.isBot);
}

func testSendMessagePostsTheForm() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"message_id":10,"chat":{"id":555},' +
                '"date":1700000000,"text":"hello world"}}');
    };
    def m as Message init sendMessage(localBot($srv), 555, "hello world");
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/sendMessage");
    testing.assertEqual($seen.contentType, "application/x-www-form-urlencoded");
    def form as map of string to string init formOf($seen);
    testing.assertEqual($form["chat_id"], "555");
    testing.assertEqual($form["text"], "hello world");
    testing.assertEqual($m.messageId, 10);
    testing.assertEqual($m.chatId, 555);
}

func testSendMessageWithSetsTheParseMode() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"message_id":11,"chat":{"id":5},"date":1,"text":"b"}}');
    };
    sendMessageWith(localBot($srv), 5, "*b*", "MarkdownV2");
    def seen as Seen init task.wait($t);
    testing.assertEqual(formOf($seen)["parse_mode"], "MarkdownV2");
}

func testSendMessageWithKeyboardAttachesTheMarkup() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"message_id":12,"chat":{"id":5},"date":1,"text":"pick"}}');
    };
    def rows as list of list of Button init [[inlineButton("Ping", "ping")]];
    sendMessageWithKeyboard(localBot($srv), 5, "pick", $rows);
    def seen as Seen init task.wait($t);
    testing.assertEqual(formOf($seen)["reply_markup"], renderInlineKeyboard($rows));
}

func testSendPhotoAndChatAction() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, '{"ok":true,"result":{"message_id":13,"chat":{"id":5},"date":1}}');
    };
    sendPhoto(localBot($srv), 5, "https://example.org/a.png", "a cat");
    def seen as Seen init task.wait($t);
    testing.assertEqual(formOf($seen)["photo"], "https://example.org/a.png");
    testing.assertEqual(formOf($seen)["caption"], "a cat");

    def srv2 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv2);
    def t2 as task of Seen init spawn {
        return answerOne($srv2, '{"ok":true,"result":true}');
    };
    testing.assertTrue(sendChatAction(localBot($srv2), 5, "typing"));
    def seen2 as Seen init task.wait($t2);
    testing.assertEqual(formOf($seen2)["action"], "typing");
}

func testAnswerCallbackQuery() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, '{"ok":true,"result":true}');
    };
    testing.assertTrue(answerCallbackQuery(localBot($srv), "cbq-99", "done"));
    def seen as Seen init task.wait($t);
    testing.assertEqual(formOf($seen)["callback_query_id"], "cbq-99");
    testing.assertEqual(formOf($seen)["text"], "done");
}

func testGetUpdatesParsesTheResult() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":[{"update_id":100,"message":{"message_id":1,' +
                '"chat":{"id":5},"date":1,"text":"ping"}}]}');
    };
    def us as list of Update init getUpdates(localBot($srv), 7, 0);
    def seen as Seen init task.wait($t);
    testing.assertEqual(formOf($seen)["offset"], "7");
    testing.assertEqual(len($us), 1);
    testing.assertEqual($us[0].updateId, 100);
    testing.assertEqual($us[0].message.text, "ping");
}

func testApiErrorThrows() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":false,"error_code":400,"description":"Bad Request: chat not found"}');
    };
    def threw as bool init false;
    try {
        sendMessage(localBot($srv), 999, "x");
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "telegram");
        testing.assertContains($e.message, "chat not found");
    }
    task.wait($t);
    testing.assertTrue($threw);
}

func testNonJsonReplyThrows() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, "<html>bad gateway</html>");
    };
    def threw as bool init false;
    try {
        getMe(localBot($srv));
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "telegram");
        testing.assertContains($e.message, "non-JSON");
    }
    task.wait($t);
    testing.assertTrue($threw);
}

# A refused connection is http's net.NetError (kind "net"), passed on with its
# fields readable and no token in its message.
func testARefusedConnectionIsANetError() {
    # Nothing listens once the server is shut down, so the POST fails in http.
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def b as Bot init localBot($srv);
    httpd.shutdown($srv);
    def threw as bool init false;
    try {
        getMe($b);
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "net");
        testing.assertEqual($e.reason, "refused");
        testing.assertEqual($e.op, "connect");
        testing.assertFalse($e.sent);
        testing.assertTrue(not strings.contains($e.message, "TESTTOKEN"));
    }
    testing.assertTrue($threw);
}

# netFailed keeps a NetError's kind and fields and redacts the token from its
# message, should one ever carry it.
func testANetErrorNeverCarriesTheToken() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def addr as string init httpd.address($srv);
    httpd.shutdown($srv);
    try {
        http.get("http://" + $addr + "/bot" + TOKEN + "/getMe", {});
        throw Error{kind: "missed", message: "a refused connection"};
    } catch (e) {
        testing.assertEqual($e.kind, "net");
        try {
            netFailed($e, TOKEN);
            throw Error{kind: "missed", message: "netFailed returned"};
        } catch (f) {
            testing.assertEqual($f.kind, "net");
            testing.assertEqual($f.reason, $e.reason);
            testing.assertEqual($f.op, $e.op);
            testing.assertTrue(not strings.contains($f.message, "TESTTOKEN"));
        }
    }
}

# A reply past json's nesting cap is kind "limit", not a TelegramError.
func testADecodingCapIsALimit() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, strings.replicate("[", 1001));
    };
    try {
        getMe(localBot($srv));
        throw Error{kind: "missed", message: "a decoding cap"};
    } catch (e) {
        testing.assertEqual($e.kind, "limit");
    }
    task.wait($t);
}

func testFileUploadsSendMultipart() {
    def dir as string init fs.makeTempDir(os.tempDir(), "telegram-test");
    def file as string init $dir + "/report.txt";
    fs.writeBytes($file, encoding.encode("utf-8", "REPORT"));
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, '{"ok":true,"result":{"message_id":14,"chat":{"id":5},"date":1}}');
    };
    def m as Message init sendDocumentFile(localBot($srv), 5, $file, "text/plain");
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/sendDocument");
    def parts as list of multipart.Part init multipart.parse($seen.contentType, $seen.body);
    testing.assertEqual(multipart.text($parts[0]), "5");
    testing.assertEqual($parts[1].name, "document");
    testing.assertEqual($parts[1].filename, "report.txt");
    testing.assertEqual(multipart.text($parts[1]), "REPORT");
    testing.assertEqual($m.messageId, 14);

    def srv2 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv2);
    def t2 as task of Seen init spawn {
        return answerOne($srv2, '{"ok":true,"result":{"message_id":15,"chat":{"id":5},"date":1}}');
    };
    sendPhotoFile(localBot($srv2), 5, $file, "");
    def seen2 as Seen init task.wait($t2);
    fs.removeAll($dir);
    testing.assertEqual($seen2.path, "/bot" + TOKEN + "/sendPhoto");
    testing.assertEqual(multipart.parse($seen2.contentType, $seen2.body)[1].name, "photo");
}

func testBotUsesThePublicApi() {
    testing.assertEqual(bot("t").baseUrl, "https://api.telegram.org");
}

func testParseUpdate() {
    def u as Update init parseUpdate(json.decode('{"update_id":300,' +
        '"message":{"message_id":1,"chat":{"id":5},"date":1,"text":"hi"}}'));
    testing.assertEqual($u.updateId, 300);
    testing.assertTrue($u.hasMessage);
    testing.assertEqual($u.message.text, "hi");
    def press as Update init parseUpdate(json.decode('{"update_id":301,' +
        '"callback_query":{"id":"cbq-1","data":"ping",' +
        '"from":{"id":42,"is_bot":false,"first_name":"Ada"}}}'));
    testing.assertEqual($press.updateId, 301);
    testing.assertTrue(not $press.hasMessage);
}

func testGetUpdatesRawKeepsButtonPresses() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":[{"update_id":100,"message":{"message_id":1,' +
                '"chat":{"id":5},"date":1,"text":"ping"}},' +
                '{"update_id":101,"callback_query":{"id":"cbq-7","data":"close",' +
                '"from":{"id":42,"is_bot":false,"first_name":"Ada"}}}]}');
    };
    def raw as list of json.Value init getUpdatesRaw(localBot($srv), 7, 0);
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/getUpdates");
    testing.assertEqual(formOf($seen)["offset"], "7");
    testing.assertEqual(len($raw), 2);
    testing.assertEqual(parseUpdate($raw[0]).message.text, "ping");
    testing.assertEqual(parseUpdate($raw[1]).updateId, 101);
    def cq as CallbackQuery init parseCallbackQuery($raw[1]);
    testing.assertEqual($cq.id, "cbq-7");
    testing.assertEqual($cq.data, "close");
    testing.assertEqual($cq.from.firstName, "Ada");
}

func badUserId() {
    parseUser(json.decode('{"result":{"id":"seven"}}'), "/result");
}

func badMessageText() {
    parseMessage(json.decode('{"result":{"message_id":1,"text":5}}'), "/result");
}

func updateWithoutId() {
    parseUpdate(json.decode('{"message":{"message_id":1}}'));
}

func resultNotAList() {
    parseUpdates(json.decode('{"ok":true,"result":5}'));
}

func okNotABool() {
    checkResponse(json.decode('{"ok":"yes"}'), 200);
}

func resultNotABool() {
    resultBool(json.decode('{"ok":true,"result":"yes"}'));
}

func testMalformedRepliesThrowTelegramErrors() {
    for (def name in [
        "badUserId",
        "badMessageText",
        "updateWithoutId",
        "resultNotAList",
        "okNotABool",
        "resultNotABool"
    ]) {
        testing.assertThrows($name, "telegram");
    }
}

func testCallbackQueryBadSenderIsOneTelegramError() {
    def threw as bool init false;
    try {
        parseCallbackQuery(json.decode('{"callback_query":{"id":"c","from":{"id":"x"}}}'));
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "telegram");
        testing.assertEqual(len(strings.split($e.message, "telegram:")), 2);
    }
    testing.assertTrue($threw);
}

func testRedactTokenPercentEncoded() {
    def token as string init "123456:ABC-secretpart";
    for (def colon in ["%3A", "%3a"]) {
        def red as string init redactToken(
            "GET /bot123456" + $colon + "ABC-secretpart/getMe",
            $token);
        testing.assertEqual($red, "GET /bot<redacted>/getMe");
    }
}

# cutShort answers one request with half a status line and closes.
func cutShort(listener as net.Listener) {
    def c as net.Conn init net.accept($listener);
    net.readBytes($c, 65536);
    net.writeBytes($c, encoding.encode("utf-8", "HTTP/1.1 200 OK\r\nContent-Le"));
    net.close($c);
}

# stall reads one request and never answers; it returns when the client
# gives up and closes.
func stall(listener as net.Listener) {
    def c as net.Conn init net.accept($listener);
    net.readBytes($c, 65536);
    try {
        net.readBytes($c, 1);
    } catch (e) { # lint-disable: L103
        # the client closed: the stall is over
    }
    net.close($c);
}

# A connection closed mid-answer is kind "closed" and a deadline kind
# "timeout", not a TelegramError; the token stays out of both messages.
func testClosedAndTimeoutKeepTheirKinds() {
    def listener as net.Listener init net.listen("127.0.0.1:0");
    def b as Bot init botWith(TOKEN, "http://" + net.address($listener));
    def cut as task of null init spawn {
        cutShort($listener);
    };
    try {
        call($b, "getMe", {}, 2000);
        throw Error{kind: "missed", message: "a cut answer"};
    } catch (e) {
        testing.assertEqual($e.kind, "closed");
        testing.assertTrue(not strings.contains($e.message, "TESTTOKEN"));
    }
    task.wait($cut);
    def slow as task of null init spawn {
        stall($listener);
    };
    try {
        call($b, "getMe", {}, 300);
        throw Error{kind: "missed", message: "a deadline"};
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
        testing.assertTrue(not strings.contains($e.message, "TESTTOKEN"));
    }
    task.wait($slow);
    net.close($listener);
}

# garbled answers one request with these bytes and closes once the client has.
func garbled(listener as net.Listener, reply as string) {
    def c as net.Conn init net.accept($listener);
    net.readBytes($c, 65536);
    net.writeBytes($c, encoding.encode("utf-8", $reply));
    net.readAll($c);
    net.close($c);
}

# An answer that is no HTTP, to a call or an upload, and a base URL `http`
# refuses are a TelegramError.
func testMalformedFramingIsATelegramError() {
    def listener as net.Listener init net.listen("127.0.0.1:0");
    def b as Bot init botWith(TOKEN, "http://" + net.address($listener));
    def form as multipart.Built init multipart.build([
        multipart.file("photo", "a.png", "image/png", encoding.encode("utf-8", "x"))
    ]);
    def badLength as string init "HTTP/1.1 200 OK\r\nContent-Length: x\r\n\r\n";
    for (def reply in ["NOT-HTTP nonsense\r\n\r\n", $badLength]) {
        for (def upload in [false, true]) {
            def t as task of null init spawn {
                garbled($listener, $reply);
            };
            try {
                if ($upload) {
                    callMultipart($b, "sendPhoto", $form, 5000);
                } else {
                    getMe($b);
                }
                throw Error{kind: "missed", message: "a garbled answer"};
            } catch (e) {
                testing.assertEqual($e.kind, "telegram");
                testing.assertEqual($e.errorCode, 0);
                testing.assertFalse(strings.contains($e.message, "TESTTOKEN"));
            }
            task.wait($t);
        }
    }
    net.close($listener);
    try {
        getMe(botWith(TOKEN, "127.0.0.1:1"));
        throw Error{kind: "missed", message: "a base URL without a scheme"};
    } catch (e) {
        testing.assertEqual($e.kind, "telegram");
        testing.assertFalse(strings.contains($e.message, "TESTTOKEN"));
    }
}

# transportFailed keeps a generic kind and redacts the token from its message.
func testTransportFailedRedactsAGenericKind() {
    try {
        transportFailed(
            Error{kind: "timeout", message: "GET /bot" + TOKEN + "/getMe timed out"},
            TOKEN);
        throw Error{kind: "missed", message: "transportFailed returned"};
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
        testing.assertEqual($e.message, "telegram: GET /bot<redacted>/getMe timed out");
    }
}

# --- tagged updates, edits, commands, webhooks, flood control ---------------

def const SECRET as string init "s3cret-TOKEN_1";

# Every update kind is tagged; messages and edits fill `message`, a button
# press `callbackQuery`, anything else only the tag.
func testUpdatesAreTaggedByKind() {
    def body as string init '{"ok":true,"result":[' +
        '{"update_id":1,"message":{"message_id":1,"chat":{"id":5},"date":1,"text":"hi",' +
        '"from":{"id":42,"is_bot":false,"first_name":"Ada","username":"ada"}}},' +
        '{"update_id":2,"edited_message":{"message_id":1,"chat":{"id":5},"date":1,"text":"hi!"}},' +
        '{"update_id":3,"callback_query":{"id":"cbq-1","data":"ping",' +
        '"from":{"id":42,"is_bot":false,"first_name":"Ada"},' +
        '"message":{"message_id":9,"chat":{"id":-100}}}},' +
        '{"update_id":4,"my_chat_member":{"chat":{"id":5}}},' +
        '{"update_id":5}]}';
    def us as list of Update init parseUpdates(json.decode($body));
    testing.assertEqual($us[0].kind, "message");
    testing.assertTrue($us[0].hasMessage);
    testing.assertEqual($us[0].message.from.username, "ada");
    testing.assertEqual($us[1].kind, "edited_message");
    testing.assertFalse($us[1].hasMessage);
    testing.assertEqual($us[1].message.text, "hi!");
    testing.assertEqual($us[2].kind, "callback_query");
    testing.assertEqual($us[2].callbackQuery.data, "ping");
    testing.assertEqual($us[2].callbackQuery.chatId, -100);
    testing.assertEqual($us[2].callbackQuery.messageId, 9);
    testing.assertEqual($us[3].kind, "my_chat_member");
    testing.assertEqual($us[4].kind, "");
}

func testCallbackQueryOfAnInlineMessage() {
    def cq as CallbackQuery init parseCallbackQuery(json.decode(
        '{"update_id":1,"callback_query":{"id":"c","inline_message_id":"AAQ-x","data":"d",' +
            '"from":{"id":1,"is_bot":false,"first_name":"B"}}}'));
    testing.assertEqual($cq.inlineMessageId, "AAQ-x");
    testing.assertEqual($cq.chatId, 0);
}

func updateNotAnObject() {
    parseUpdate(json.decode('[1]'));
}

func testUpdateNotAnObjectIsATelegramError() {
    testing.assertThrows("updateNotAnObject", "telegram");
}

func testEditMessageTextWithKeyboard() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"message_id":9,"chat":{"id":5},"date":1,"text":"done"}}');
    };
    def rows as list of list of Button init [[inlineButton("Again", "again")]];
    def m as Message init editMessageTextWithKeyboard(localBot($srv), 5, 9, "done", $rows);
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/editMessageText");
    def form as map of string to string init formOf($seen);
    testing.assertEqual($form["chat_id"], "5");
    testing.assertEqual($form["message_id"], "9");
    testing.assertEqual($form["text"], "done");
    testing.assertEqual($form["reply_markup"], renderInlineKeyboard($rows));
    testing.assertEqual($m.text, "done");
}

func testEditMessageTextAndMarkup() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne(
            $srv,
            '{"ok":true,"result":{"message_id":9,"chat":{"id":5},"date":1,"text":"x"}}');
    };
    editMessageText(localBot($srv), 5, 9, "x");
    def seen as Seen init task.wait($t);
    testing.assertFalse(maps.has(formOf($seen), "reply_markup"));

    def srv2 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv2);
    def t2 as task of Seen init spawn {
        return answerOne($srv2, '{"ok":true,"result":{"message_id":9,"chat":{"id":5},"date":1}}');
    };
    def none as list of list of Button init [];
    editMessageReplyMarkup(localBot($srv2), 5, 9, $none);
    def seen2 as Seen init task.wait($t2);
    testing.assertEqual($seen2.path, "/bot" + TOKEN + "/editMessageReplyMarkup");
    testing.assertEqual(formOf($seen2)["reply_markup"], '{"inline_keyboard":[]}');
}

func editEmptyText() {
    editMessageText(botWith(TOKEN, "http://127.0.0.1:1"), 5, 9, "");
}

func editNoMessage() {
    editMessageReplyMarkup(botWith(TOKEN, "http://127.0.0.1:1"), 5, 0, []);
}

# Bad edits are refused before anything is sent (port 1 would be "net").
func testEditsCheckTheirInput() {
    testing.assertThrows("editEmptyText", "telegram");
    testing.assertThrows("editNoMessage", "telegram");
}

func testSetAndReadTheCommandMenu() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, '{"ok":true,"result":true}');
    };
    testing.assertTrue(setMyCommands(
        localBot($srv),
        [botCommand("start", "Start the bot"), botCommand("help", "Show the commands")]));
    def seen as Seen init task.wait($t);
    testing.assertEqual($seen.path, "/bot" + TOKEN + "/setMyCommands");
    testing.assertEqual(
        formOf($seen)["commands"],
        '[{"command":"start","description":"Start the bot"},' +
            '{"command":"help","description":"Show the commands"}]');

    def srv2 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv2);
    def t2 as task of Seen init spawn {
        return answerOne($srv2, '{"ok":true,"result":[{"command":"start","description":"Start"}]}');
    };
    def menu as list of BotCommand init getMyCommands(localBot($srv2));
    task.wait($t2);
    testing.assertEqual(len($menu), 1);
    testing.assertEqual($menu[0].command, "start");

    def srv3 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv3);
    def t3 as task of Seen init spawn {
        return answerOne($srv3, '{"ok":true,"result":true}');
    };
    testing.assertTrue(deleteMyCommands(localBot($srv3)));
    testing.assertEqual(task.wait($t3).path, "/bot" + TOKEN + "/deleteMyCommands");
}

func commandWithSlash() {
    botCommand("/start", "x");
}

func commandUpperCase() {
    botCommand("Start", "x");
}

func commandNoDescription() {
    botCommand("start", "");
}

func commandListedTwice() {
    setMyCommands(
        botWith(TOKEN, "http://127.0.0.1:1"),
        [botCommand("a", "x"), botCommand("a", "y")]);
}

func commandStructUnchecked() {
    setMyCommands(
        botWith(TOKEN, "http://127.0.0.1:1"),
        [BotCommand{command: "a b", description: "x"}]);
}

func testCommandsAreChecked() {
    for (def name in [
        "commandWithSlash",
        "commandUpperCase",
        "commandNoDescription",
        "commandListedTwice",
        "commandStructUnchecked"
    ]) {
        testing.assertThrows($name, "telegram");
    }
}

func testWebhookSetupCalls() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of Seen init spawn {
        return answerOne($srv, '{"ok":true,"result":true}');
    };
    testing.assertTrue(setWebhook(localBot($srv), "https://bot.example.org/hook", SECRET));
    def form as map of string to string init formOf(task.wait($t));
    testing.assertEqual($form["url"], "https://bot.example.org/hook");
    testing.assertEqual($form["secret_token"], SECRET);

    def srv2 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv2);
    def t2 as task of Seen init spawn {
        return answerOne($srv2, '{"ok":true,"result":true}');
    };
    testing.assertTrue(deleteWebhook(localBot($srv2), true));
    testing.assertEqual(formOf(task.wait($t2))["drop_pending_updates"], "true");

    def srv3 as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv3);
    def t3 as task of Seen init spawn {
        return answerOne(
            $srv3,
            '{"ok":true,"result":{"url":"https://bot.example.org/hook",' +
                '"has_custom_certificate":false,"pending_update_count":3,' +
                '"last_error_date":1700000000,"last_error_message":"Connection refused",' +
                '"max_connections":40,"ip_address":"192.0.2.1"}}');
    };
    def info as WebhookInfo init getWebhookInfo(localBot($srv3));
    task.wait($t3);
    testing.assertEqual($info.url, "https://bot.example.org/hook");
    testing.assertEqual($info.pendingUpdateCount, 3);
    testing.assertEqual($info.lastErrorMessage, "Connection refused");
    testing.assertEqual($info.maxConnections, 40);
    testing.assertEqual($info.ipAddress, "192.0.2.1");
}

func webhookPlainHttp() {
    setWebhook(botWith(TOKEN, "http://127.0.0.1:1"), "http://bot.example.org/hook", SECRET);
}

func webhookNoSecret() {
    setWebhook(botWith(TOKEN, "http://127.0.0.1:1"), "https://bot.example.org/hook", "");
}

func webhookBadSecret() {
    setWebhook(botWith(TOKEN, "http://127.0.0.1:1"), "https://bot.example.org/hook", "no spaces");
}

func testWebhookSetupIsChecked() {
    testing.assertThrows("webhookPlainHttp", "telegram");
    testing.assertThrows("webhookNoSecret", "telegram");
    testing.assertThrows("webhookBadSecret", "telegram");
}

# The status a parseWebhook call fails with, 0 when it succeeds.
func webhookStatus(header as string, body as string) {
    try {
        parseWebhook($header, $body, SECRET);
    } catch (e) {
        return $e.status;
    }
    return 0;
}

func testParseWebhookChecksTheSecretFirst() {
    def body as string init '{"update_id":7,' +
        '"message":{"message_id":1,"chat":{"id":5},"date":1,"text":"hi"}}';
    testing.assertEqual(parseWebhook(SECRET, $body, SECRET).message.text, "hi");
    testing.assertEqual(webhookStatus("", $body), 401);
    testing.assertEqual(webhookStatus("s3cret-TOKEN_2", $body), 401);
    # A wrong token is refused before the body is looked at.
    testing.assertEqual(webhookStatus("wrong", "not json"), 401);
    testing.assertEqual(webhookStatus(SECRET, "not json"), 400);
    testing.assertEqual(webhookStatus(SECRET, '{"message":{}}'), 400);
}

# A web route handing the request to webhookUpdate.
func hookRoute(ctx as web.Context) {
    def u as Update init webhookUpdate($ctx, SECRET);
    web.text($ctx, 200, $u.kind + ":" + $u.message.text);
}

# The status and body of one POST to the hook.
func postHook(addr as string, header as string, body as string) {
    def headers as map of string to string init {"Content-Type": "application/json"};
    if ($header != "") {
        $headers[WEBHOOK_SECRET_HEADER] = $header;
    }
    def r as http.Response init http.send(
        "POST",
        "http://" + $addr + "/hook",
        $headers,
        $body,
        httpOptions(5000));
    return convert.toString($r.status) + " " + strings.trim($r.body);
}

func testWebhookUpdateInAWebApp() {
    def app as web.App init web.new();
    $app = web.post($app, "/hook", hookRoute);
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def addr as string init httpd.address($srv);
    def serving as task of null init spawn {
        web.serveOn($app, $srv);
    };
    def body as string init '{"update_id":7,' +
        '"message":{"message_id":1,"chat":{"id":5},"date":1,"text":"hi"}}';
    def ok as string init postHook($addr, SECRET, $body);
    def noToken as string init postHook($addr, "", $body);
    def badBody as string init postHook($addr, SECRET, "[");
    httpd.shutdown($srv);
    task.wait($serving);
    testing.assertEqual($ok, "200 message:hi");
    testing.assertTrue(strings.startsWith($noToken, "401 "));
    testing.assertTrue(strings.startsWith($badBody, "400 "));
}

func testWaitForRetry() {
    def flood as TelegramError init TelegramError{
        kind: "telegram",
        message: "telegram: Too Many Requests",
        errorCode: 429,
        retryAfter: 1,
        migrateToChatId: 0,
        status: 429
    };
    testing.assertFalse(waitForRetry($flood, 0));
    def start as time.Time init time.now();
    testing.assertTrue(waitForRetry($flood, 5));
    testing.assertTrue(time.milliseconds(time.sub(time.now(), $start)) >= 900);
    def other as TelegramError init $flood;
    $other.retryAfter = 0;
    testing.assertFalse(waitForRetry($other, 60));
}

func waitNegative() {
    def e as TelegramError;
    waitForRetry($e, -1);
}

func testWaitForRetryRefusesANegativeBound() {
    testing.assertThrows("waitNegative", "telegram");
}

# --- strictness: replies, updates and inputs Telegram would refuse ----------

func messageNotAnObject() {
    parseUpdate(json.decode('{"update_id":1,"message":5}'));
}

func messageWithoutChat() {
    parseUpdate(json.decode('{"update_id":1,"message":{"message_id":1,"date":1}}'));
}

func senderNotAnObject() {
    parseUpdate(json.decode('{"update_id":1,"message":{"message_id":1,"chat":{"id":5},"date":1,' +
        '"from":5}}'));
}

func pressNotAnObject() {
    parseUpdate(json.decode('{"update_id":1,"callback_query":"x"}'));
}

func pressWithoutSender() {
    parseCallbackQuery(json.decode('{"update_id":1,"callback_query":{"id":"c"}}'));
}

func replyWithoutResult() {
    parseMessage(json.decode('{"ok":true}'), "/result");
}

func userWithoutFirstName() {
    parseUser(json.decode('{"result":{"id":1,"is_bot":true}}'), "/result");
}

# A payload that is missing, of the wrong type or without the fields Telegram
# always sends is a telegram error, never a zero-valued struct.
func testMalformedPayloadsAreRefused() {
    for (def name in [
        "messageNotAnObject",
        "messageWithoutChat",
        "senderNotAnObject",
        "pressNotAnObject",
        "pressWithoutSender",
        "replyWithoutResult",
        "userWithoutFirstName"
    ]) {
        testing.assertThrows($name, "telegram");
    }
}

func urlButtonWithoutUrl() {
    urlButton("Open", "");
}

func buttonWithoutLabel() {
    inlineButton("", "x");
}

func callbackDataTooLong() {
    inlineButton("Big", strings.replicate("é", 33));
}

func buttonWithBothActions() {
    renderInlineKeyboard([[Button{text: "Both", url: "https://example.org", callbackData: "x"}]]);
}

func testButtonsAreChecked() {
    for (def name in [
        "urlButtonWithoutUrl",
        "buttonWithoutLabel",
        "callbackDataTooLong",
        "buttonWithBothActions"
    ]) {
        testing.assertThrows($name, "telegram");
    }
    # 64 bytes is the most callback data may hold.
    testing.assertEqual(
        inlineButton("Max", strings.replicate("é", 32)).callbackData,
        strings.replicate("é", 32));
}

func pollNegative() {
    getUpdates(botWith(TOKEN, "http://127.0.0.1:1"), 0, -5);
}

func pollHuge() {
    getUpdatesRaw(botWith(TOKEN, "http://127.0.0.1:1"), 0, 9223372036854775000);
}

# A poll timeout the read deadline cannot follow is refused before sending.
func testPollTimeoutIsChecked() {
    testing.assertThrows("pollNegative", "telegram");
    testing.assertThrows("pollHuge", "telegram");
}

func sendEmptyText() {
    sendMessage(botWith(TOKEN, "http://127.0.0.1:1"), 5, "");
}

func sendKeyboardEmptyText() {
    sendMessageWithKeyboard(
        botWith(TOKEN, "http://127.0.0.1:1"),
        5,
        "",
        [[inlineButton("a", "a")]]);
}

func answerWithoutId() {
    answerCallbackQuery(botWith(TOKEN, "http://127.0.0.1:1"), "", "");
}

func answerTooLong() {
    answerCallbackQuery(botWith(TOKEN, "http://127.0.0.1:1"), "cbq", strings.replicate("x", 201));
}

# Inputs Telegram refuses are refused locally (port 1 would be kind "net").
func testEmptyTextsAndAnswersAreRefused() {
    for (def fn in ["sendEmptyText", "sendKeyboardEmptyText", "answerWithoutId", "answerTooLong"]) {
        testing.assertThrows($fn, "telegram");
    }
}

# The secret is compared by digest, so tokens of any length are told apart.
func testSecretCompareByDigest() {
    testing.assertEqual(webhookStatus(SECRET + "x", '{}'), 401);
    testing.assertEqual(webhookStatus("s", '{}'), 401);
}

# answerLatin1 answers one request with a page that is not UTF-8, as a proxy
# in front of the API may.
func answerLatin1(srv as httpd.Server, status as int) {
    def page as bytes init encoding.encode("utf-8", "Zugriff verweigert f");
    $page[] = 0xfc;
    httpd.respond(httpd.accept($srv), $status, $page);
}

func testAReplyThatIsNotUtf8KeepsItsStatus() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    defer httpd.shutdown($srv);
    def t as task of null init spawn {
        answerLatin1($srv, 502);
    };
    def got as TelegramError;
    try {
        getMe(localBot($srv));
    } catch (e) {
        $got = $e;
    }
    task.wait($t);
    testing.assertEqual($got.kind, "telegram");
    testing.assertEqual($got.status, 502);
}

func testAMalformedApiErrorKeepsItsStatus() {
    for (def bad in [
        '{"ok":"yes"}',
        '{"ok":false,"error_code":99999999999999999999999}',
        '{"ok":false,"description":7}'
    ]) {
        def got as TelegramError;
        try {
            checkResponse(json.decode($bad), 403);
        } catch (e) {
            $got = $e;
        }
        testing.assertEqual($got.kind, "telegram");
        testing.assertEqual($got.status, 403);
    }
}

func resultIsAnObject() {
    parseUpdates(json.decode('{"ok":true,"result":{}}'));
}

func testAnObjectIsNoUpdateList() {
    testing.assertThrows("resultIsAnObject", "telegram");
}
