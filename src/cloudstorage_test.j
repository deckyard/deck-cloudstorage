# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The conformance suite: jennifer test src/cloudstorage_test.j
 *
 * Every verb runs against a loopback `httpd` fake of each backend. The fake
 * answers canned Koofr, Seafile, Microsoft Graph, WebDAV and S3 replies, one
 * per request, and records what it received, so each test checks the
 * requests the backend sent and that the five replies normalise to the same
 * values. Verbs run through `act`, which catches any failure into an
 * `Outcome`, so a failing verb never leaves the fake waiting.
 */
use channel;
use httpd;
use task;
use testing;
import "oauth.j" as oauth;

# The fixture time: 2026-12-09T10:00:00Z.
def const T as int init 1796810400;

# The Seafile library of the fixtures.
def const LIB as string init "6b0e2c34-1d2a-4f5e-9a8b-0c1d2e3f4a5b";

# A staging folder's random name, as `linesOf` hides it.
def const STAGED as string init '\.cloudstorage-[0-9a-f-]{36}';

# The idle timeout of every test client, so a request the fake does not
# answer fails quickly.
def const QUICK_MS as int init 3000;

/** A canned reply. `BASE` in a header or the body stands for the server's URL. */
def struct Reply {
    status as int,
    headers as map of string to string,
    body as string
};

/** One request as the fake server saw it. */
def struct Seen {
    method as string,
    path as string,
    query as string,
    destination as string,
    copySource as string,
    body as string
};

/** A running fake server. */
def struct Fake {
    srv as httpd.Server,
    url as string,
    ch as channel of Seen,
    t as task of null
};

/** What a verb did: its result, or the error it threw. */
def struct Outcome {
    kind as string,
    message as string,
    status as int,
    backend as string,
    entry as Entry,
    entries as list of Entry,
    flag as bool,
    data as string
};

/** A verb's run on one backend: what it did and the requests it sent. */
def struct Run {
    out as Outcome,
    lines as list of string,
    bodies as list of string
};

/** The replies of one backend for one scenario, and the requests expected. */
def struct Scenario {
    replies as list of Reply,
    lines as list of string
};

/**
 * Answer one request per reply, in order, recording each.
 *
 * @param srv {httpd.Server} the listening server
 * @param base {string} the server's URL, for `BASE`
 * @param replies {list of Reply} the replies
 * @param ch {channel of Seen} where the requests go
 */
func serve(srv as httpd.Server, base as string, replies as list of Reply, ch as channel of Seen) {
    for (def r in $replies) {
        def req as httpd.Request init httpd.accept($srv);
        def text as string init "";
        try {
            $text = encoding.decode("utf-8", httpd.body($req));
        } catch (e) {
            $text = "<binary>";
        }
        channel.send(
            $ch,
            Seen{
                method: httpd.method($req),
                path: httpd.path($req),
                query: httpd.rawQuery($req),
                destination: httpd.header($req, "Destination"),
                copySource: httpd.header($req, "x-amz-copy-source"),
                body: $text
            });
        httpd.setHeader($req, "Content-Type", "application/json");
        for (def name in lists.sort(maps.keys($r.headers))) {
            httpd.setHeader($req, $name, strings.replace($r.headers[$name], "BASE", $base));
        }
        httpd.respond($req, $r.status, strings.replace($r.body, "BASE", $base));
    }
}

/**
 * Start a fake server that gives these replies.
 *
 * @param replies {list of Reply} the replies
 * @return {Fake} the server
 */
func fake(replies as list of Reply) {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def base as string init "http://" + httpd.address($srv);
    def ch as channel of Seen init channel.make(len($replies) + 1);
    def t as task of null init spawn {
        serve($srv, $base, $replies, $ch);
        return;
    };
    return Fake{srv: $srv, url: $base, ch: $ch, t: $t};
}

/**
 * Stop a fake server, also one still waiting for a request.
 *
 * @param fk {Fake} the server
 * @return {list of Seen} what it received
 */
func finish(fk as Fake) {
    httpd.shutdown($fk.srv);
    try {
        task.wait($fk.t);
    } catch (e) {
        # it was waiting for a request the verb never sent
        task.discard($fk.t);
    }
    def seen as list of Seen init [];
    while (channel.size($fk.ch) > 0) {
        $seen[] = channel.recv($fk.ch);
    }
    return $seen;
}

/**
 * A reply.
 *
 * @param status {int} the HTTP status
 * @param body {string} the body
 * @return {Reply} the reply
 */
func answer(status as int, body as string) {
    return Reply{status: $status, headers: {}, body: $body};
}

/**
 * A 200 reply.
 *
 * @param body {string} the body
 * @return {Reply} the reply
 */
func ok(body as string) {
    return answer(200, $body);
}

/**
 * A reply with headers.
 *
 * @param status {int} the HTTP status
 * @param headers {map of string to string} the headers
 * @param body {string} the body
 * @return {Reply} the reply
 */
func headed(status as int, headers as map of string to string, body as string) {
    return Reply{status: $status, headers: $headers, body: $body};
}

/**
 * The requests as lines: `METHOD path?query`, then ` -> destination` (WebDAV)
 * or ` <- copy source` (S3); the backend first.
 *
 * @param backend {string} the backend
 * @param seen {list of Seen} the requests
 * @return {list of string} the lines
 */
func linesOf(backend as string, seen as list of Seen) {
    def out as list of string init [$backend];
    for (def s in $seen) {
        def line as string init $s.method + " " + $s.path;
        if ($s.query != "") {
            $line = $line + "?" + $s.query;
        }
        $line = regex.replace(STAGED, $line, ".cloudstorage-X");
        if ($s.destination != "") {
            $line = $line + " -> " + regex.replace('^https?://[^/]+', $s.destination, "");
        }
        if ($s.copySource != "") {
            $line = $line + " <- " + $s.copySource;
        }
        $out[] = $line;
    }
    return $out;
}

/**
 * A token that stays valid through a test.
 *
 * @return {oauth.Token} the token
 */
func token() {
    return oauth.Token{
        accessToken: "at-1",
        tokenType: "Bearer",
        refreshToken: "rt-1",
        scope: "Files.ReadWrite",
        expiresAt: time.unix(time.now()) + 3600,
        idToken: "",
        extra: {}
    };
}

/**
 * The store of a backend on a fake server, with credentials.
 *
 * @param backend {string} one of `BACKENDS`
 * @param url {string} the server's URL
 * @return {Store} the store
 */
func storeAt(backend as string, url as string) {
    match ($backend) {
        when "koofr" {
            return fromKoofr(
                koofr.withTimeout(koofr.withToken(koofr.client($url), "t0k3n"), QUICK_MS),
                "m1");
        }
        when "seafile" {
            return fromSeafile(
                seafile.withTimeout(seafile.withToken(seafile.client($url), "t0k3n"), QUICK_MS),
                LIB);
        }
        when "onedrive" {
            def o as onedrive.Options;
            $o.timeoutMs = QUICK_MS;
            $o.backoffMs = 1;
            def c as onedrive.Client init onedrive.client(
                onedrive.config("common", "cid", ""),
                token());
            def graph as onedrive.Client init onedrive.withGraphUrl($c, $url + "/v1.0");
            return fromOnedrive(onedrive.withOptions($graph, $o));
        }
        when "webdav" {
            return fromWebdav(webdav.withTimeout(
                webdav.withToken(webdav.connect($url + "/dav"), "t0k3n"),
                QUICK_MS));
        }
    }
    def c as s3.Client init s3.connect($url, "us-east-1", "AKIDEXAMPLE", "secret");
    $c.timeoutMs = QUICK_MS;
    return fromS3($c, "bkt");
}

/**
 * Run a verb by name, catching any failure.
 *
 * @param s {Store} the store
 * @param op {string} the verb
 * @param a {string} its first path
 * @param b {string} the second path of `move` / `copy`, the content of
 *   `put`, the cap of `get` ("" for 0)
 * @return {Outcome} what it did
 */
func act(s as Store, op as string, a as string, b as string) {
    def out as Outcome;
    try {
        match ($op) {
            when "stat" { $out.entry = stat($s, $a); }
            when "exists" { $out.flag = exists($s, $a); }
            when "list" { $out.entries = listDir($s, $a); }
            when "get" {
                def cap as int init 0;
                if ($b != "") {
                    $cap = convert.toInt($b);
                }
                $out.data = encoding.decode("utf-8", get($s, $a, $cap));
            }
            when "put" { put($s, $a, encoding.encode("utf-8", $b)); }
            when "mkdirAll" { mkdirAll($s, $a); }
            when "remove" { remove($s, $a); }
            when "move" { move($s, $a, $b); }
            when "copy" { copy($s, $a, $b); }
            else { throw Error{kind: "test", message: "no verb " + $op}; }
        }
    } catch (e) {
        $out.kind = $e.kind;
        $out.message = $e.message;
        try {
            $out.status = $e.status;
        } catch (none) {
            $out.status = 0;
        }
        try {
            $out.backend = $e.backend;
        } catch (none) {
            $out.backend = "";
        }
    }
    return $out;
}

/**
 * Run a verb on a backend against a fake.
 *
 * @param backend {string} the backend
 * @param sc {Scenario} its replies
 * @param op {string} the verb
 * @param a {string} as `act`
 * @param b {string} as `act`
 * @return {Run} the outcome and the requests
 */
func runOn(backend as string, sc as Scenario, op as string, a as string, b as string) {
    def fk as Fake init fake($sc.replies);
    def out as Outcome init act(storeAt($backend, $fk.url), $op, $a, $b);
    def seen as list of Seen init finish($fk);
    def bodies as list of string init [];
    for (def x in $seen) {
        $bodies[] = $x.body;
    }
    return Run{out: $out, lines: linesOf($backend, $seen), bodies: $bodies};
}

/**
 * Check a run: no error, and the requests expected.
 *
 * @param backend {string} the backend
 * @param sc {Scenario} the scenario
 * @param r {Run} the run
 */
func succeeded(backend as string, sc as Scenario, r as Run) {
    testing.assertEqual([$backend, $r.out.kind, $r.out.message], [$backend, "", ""]);
    testing.assertEqual($r.lines, lists.concat([$backend], $sc.lines));
}

/**
 * Check a run that failed with a CloudstorageError, and its requests.
 *
 * @param backend {string} the backend
 * @param sc {Scenario} the scenario
 * @param r {Run} the run
 * @param status {int} the status expected
 */
func failedWith(backend as string, sc as Scenario, r as Run, status as int) {
    testing.assertEqual(
        [$backend, $r.out.kind, convert.toString($r.out.status), $r.out.backend],
        [$backend, ERROR_KIND, convert.toString($status), $backend]);
    testing.assertEqual($r.lines, lists.concat([$backend], $sc.lines));
}

# --- fixtures ---------------------------------------------------------------

/**
 * The entry of the fixture file `a.txt`, 5 bytes, tag `e1`.
 *
 * @param path {string} its path
 * @return {Entry} the entry
 */
func fileEntry(path as string) {
    return Entry{path: $path, name: nameOf($path), isDir: false, size: 5, modified: T, etag: "e1"};
}

/**
 * The entry of a fixture folder; S3 reports no time for one.
 *
 * @param backend {string} the backend
 * @param path {string} its path
 * @return {Entry} the entry
 */
func dirEntry(backend as string, path as string) {
    def m as int init T;
    if ($backend == "s3") {
        $m = 0;
    }
    return Entry{path: $path, name: nameOf($path), isDir: true, size: 0, modified: $m, etag: ""};
}

/**
 * A Koofr file object.
 *
 * @param name {string} its name
 * @param isDir {bool} a folder
 * @return {string} the JSON
 */
func koofrFile(name as string, isDir as bool) {
    if ($isDir) {
        return '{"name":"' + $name + '","type":"dir","size":0,"modified":1796810400000,' +
            '"contentType":"","hash":""}';
    }
    return '{"name":"' + $name + '","type":"file","size":5,"modified":1796810400000,' +
        '"contentType":"text/plain","hash":"e1"}';
}

/** Koofr's 404. */
def const KOOFR_MISSING as string init '{"error":{"code":"NotFound","message":"Not found"}}';

/** Seafile's 404 for a file. */
def const SEAFILE_NO_FILE as string init '{"error_msg":"File /x not found."}';

/** Seafile's 404 for a folder. */
def const SEAFILE_NO_DIR as string init '{"error_msg":"Folder /x not found."}';

/**
 * A Seafile listing item.
 *
 * @param dir {string} its folder
 * @param name {string} its name
 * @param isDir {bool} a folder
 * @return {string} the JSON
 */
func seafileItem(dir as string, name as string, isDir as bool) {
    if ($isDir) {
        return '{"name":"' + $name +
            '","type":"dir","id":"0000000000000000000000000000000000000000",' +
            '"mtime":1796810400,"parent_dir":"' + $dir + '","permission":"rw"}';
    }
    return '{"name":"' + $name + '","type":"file","id":"e1","size":5,"mtime":1796810400,' +
        '"parent_dir":"' + $dir + '","permission":"rw","modifier_email":"a@b.c"}';
}

/**
 * A Graph driveItem.
 *
 * @param dir {string} its folder
 * @param name {string} its name
 * @param isDir {bool} a folder
 * @return {string} the JSON
 */
func graphItem(dir as string, name as string, isDir as bool) {
    def parent as string init '"parentReference":{"driveId":"d1","id":"p1","path":"/drive/root:' +
        $dir + '"}';
    if ($isDir) {
        return '{"id":"id-' + $name + '","name":"' + $name +
            '","size":10,"folder":{"childCount":1},' +
            '"lastModifiedDateTime":"2026-12-09T10:00:00Z","cTag":"c9",' + $parent + '}';
    }
    return '{"id":"id-' + $name + '","name":"' + $name + '","size":5,' +
        '"file":{"mimeType":"text/plain"},"cTag":"e1",' +
        '"lastModifiedDateTime":"2026-12-09T10:00:00Z",' + $parent + '}';
}

/** Graph's 404. */
def const GRAPH_MISSING as string init '{"error":{"code":"itemNotFound","message":"missing"}}';

/**
 * A WebDAV resource as a `207 Multi-Status` member.
 *
 * @param path {string} its path below `/dav`
 * @param isDir {bool} a collection
 * @return {webdav.Resource} the resource
 */
func davResource(path as string, isDir as bool) {
    def href as string init "/dav" + $path;
    def size as int init 5;
    def etag as string init "e1";
    if ($isDir) {
        $href = $href + "/";
        $size = 0;
        $etag = "";
    }
    return webdav.Resource{
        href: $href,
        name: nameOf($path),
        isDir: $isDir,
        size: $size,
        modified: T,
        etag: $etag,
        contentType: "",
        quotaUsed: -1,
        quotaAvailable: -1,
        props: {}
    };
}

/**
 * A `207 Multi-Status` reply.
 *
 * @param resources {list of webdav.Resource} the members
 * @return {Reply} the reply
 */
func multi(resources as list of webdav.Resource) {
    return headed(207, {"Content-Type": "application/xml"}, webdav.multistatus($resources));
}

/**
 * An S3 ListObjectsV2 page of 5-byte objects; a key ending in `/` is a
 * zero-byte folder marker.
 *
 * @param keys {list of string} the keys
 * @return {Reply} the reply
 */
func listing(keys as list of string) {
    def parts as list of string init [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">',
        '<Name>bkt</Name><KeyCount>' + convert.toString(len($keys)) + '</KeyCount>',
        '<MaxKeys>1000</MaxKeys><IsTruncated>false</IsTruncated>'
    ];
    for (def k in $keys) {
        def size as string init "5";
        if (strings.endsWith($k, "/")) {
            $size = "0";
        }
        $parts[] = '<Contents><Key>' + $k + '</Key><LastModified>2026-12-09T10:00:00.000Z' +
            '</LastModified><ETag>e1</ETag><Size>' + $size +
            '</Size><StorageClass>STANDARD</StorageClass></Contents>';
    }
    $parts[] = '</ListBucketResult>';
    return headed(200, {"Content-Type": "application/xml"}, strings.join($parts, ""));
}

/**
 * An S3 HEAD reply for a 5-byte object.
 *
 * @return {Reply} the reply
 */
func s3Found() {
    return headed(
        200,
        {
            "Content-Type": "text/plain",
            "ETag": "e1",
            "Last-Modified": "Wed, 09 Dec 2026 10:00:00 GMT"
        },
        "hello");
}

/** S3's 404 to a HEAD. */
def const S3_MISSING as int init 404;

/**
 * A scenario.
 *
 * @param replies {list of Reply} the replies
 * @param lines {list of string} the requests expected
 * @return {Scenario} the scenario
 */
func scene(replies as list of Reply, lines as list of string) {
    return Scenario{replies: $replies, lines: $lines};
}

# The Koofr file routes of mount m1.
def const KF as string init "/api/v2.1/mounts/m1/files/";

# Seafile's v2.1 routes of the fixture library.
def const SF as string init "/api/v2.1/repos/" + LIB;

# Seafile's api2 routes of the fixture library.
def const SF2 as string init "/api2/repos/" + LIB;

# Graph's path routes of the user's drive.
def const GR as string init "/v1.0/me/drive/root:";

/**
 * Koofr's `files/info` request line of a path.
 *
 * @param query {string} the encoded path
 * @return {string} the line
 */
func koofrInfo(query as string) {
    return "GET " + KF + "info?path=" + $query;
}

/**
 * Seafile's file detail request line.
 *
 * @param query {string} the encoded path
 * @return {string} the line
 */
func seafileFileLine(query as string) {
    return "GET " + SF + "/file/?p=" + $query;
}

/**
 * Seafile's folder detail request line.
 *
 * @param query {string} the encoded path
 * @return {string} the line
 */
func seafileDirLine(query as string) {
    return "GET " + SF + "/dir/detail/?path=" + $query;
}

/** Graph's request line of the missing fixture path. */
def const GR_NONE as string init "GET " + GR + "/docs/none";

/** Seafile's plain success reply. */
def const SUCCESS as string init '"success"';

/** Koofr's 403. */
def const KOOFR_FORBIDDEN as string init '{"error":{"code":"Forbidden","message":"no"}}';

/** Seafile's folder detail reply of the fixture folder. */
def const SEAFILE_DIR_DETAIL as string init '{"name":"sub","mtime":1796810400,"permission":"rw"}';

# --- stat and exists --------------------------------------------------------

/**
 * `stat` of the file `/docs/a.txt`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func statFile(b as string) {
    match ($b) {
        when "koofr" {
            return scene([ok(koofrFile("a.txt", false))], [koofrInfo("%2Fdocs%2Fa.txt")]);
        }
        when "seafile" {
            return scene(
                [ok(seafileItem("/docs", "a.txt", false))],
                [seafileFileLine("%2Fdocs%2Fa.txt")]);
        }
        when "onedrive" {
            return scene([ok(graphItem("/docs", "a.txt", false))], ["GET " + GR + "/docs/a.txt"]);
        }
        when "webdav" {
            return scene(
                [multi([davResource("/docs/a.txt", false)])],
                ["PROPFIND /dav/docs/a.txt"]);
        }
    }
    return scene([s3Found()], ["HEAD /bkt/docs/a.txt"]);
}

func testStatFile() {
    for (def b in BACKENDS) {
        def sc as Scenario init statFile($b);
        def r as Run init runOn($b, $sc, "stat", "/docs/a.txt", "");
        succeeded($b, $sc, $r);
        testing.assertEqual($r.out.entry, fileEntry("/docs/a.txt"));
    }
}

/**
 * `stat` of the folder `/docs/sub`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func statDir(b as string) {
    match ($b) {
        when "koofr" { return scene([ok(koofrFile("sub", true))], [koofrInfo("%2Fdocs%2Fsub")]); }
        when "seafile" {
            return scene(
                [answer(404, SEAFILE_NO_FILE), ok(SEAFILE_DIR_DETAIL)],
                [seafileFileLine("%2Fdocs%2Fsub"), seafileDirLine("%2Fdocs%2Fsub")]);
        }
        when "onedrive" {
            return scene([ok(graphItem("/docs", "sub", true))], ["GET " + GR + "/docs/sub"]);
        }
        when "webdav" {
            return scene([multi([davResource("/docs/sub", true)])], ["PROPFIND /dav/docs/sub"]);
        }
    }
    return scene(
        [answer(S3_MISSING, ""), listing(["docs/a.txt", "docs/sub/b.txt"])],
        ["HEAD /bkt/docs/sub", "GET /bkt?list-type=2&prefix=docs%2Fsub%2F"]);
}

func testStatFolder() {
    for (def b in BACKENDS) {
        def sc as Scenario init statDir($b);
        def r as Run init runOn($b, $sc, "stat", "/docs/sub", "");
        succeeded($b, $sc, $r);
        testing.assertEqual($r.out.entry, dirEntry($b, "/docs/sub"));
    }
}

/**
 * `stat` of `/docs/none`, which does not exist.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func statMissing(b as string) {
    match ($b) {
        when "koofr" { return scene([answer(404, KOOFR_MISSING)], [koofrInfo("%2Fdocs%2Fnone")]); }
        when "seafile" {
            return scene(
                [answer(404, SEAFILE_NO_FILE), answer(404, SEAFILE_NO_DIR)],
                [seafileFileLine("%2Fdocs%2Fnone"), seafileDirLine("%2Fdocs%2Fnone")]);
        }
        when "onedrive" { return scene([answer(404, GRAPH_MISSING)], [GR_NONE]); }
        when "webdav" { return scene([answer(404, "")], ["PROPFIND /dav/docs/none"]); }
    }
    return scene(
        [answer(S3_MISSING, ""), listing(["docs/a.txt", "docs/nonesuch"])],
        ["HEAD /bkt/docs/none", "GET /bkt?list-type=2&prefix=docs%2Fnone%2F"]);
}

func testStatMissingIs404() {
    for (def b in BACKENDS) {
        def sc as Scenario init statMissing($b);
        failedWith($b, $sc, runOn($b, $sc, "stat", "/docs/none", ""), 404);
    }
}

func testStatRootSendsNothing() {
    for (def b in BACKENDS) {
        def r as Run init runOn($b, scene([], []), "stat", "/", "");
        succeeded($b, scene([], []), $r);
        testing.assertEqual(
            $r.out.entry,
            Entry{path: "/", name: "", isDir: true, size: 0, modified: 0, etag: ""});
    }
}

func testExistsFile() {
    for (def b in BACKENDS) {
        def sc as Scenario init statFile($b);
        def r as Run init runOn($b, $sc, "exists", "/docs/a.txt", "");
        succeeded($b, $sc, $r);
        testing.assertTrue($r.out.flag);
    }
}

/**
 * `exists` of `/docs/none`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func existsMissing(b as string) {
    if ($b == "seafile") {
        return scene(
            [answer(404, SEAFILE_NO_FILE), answer(404, SEAFILE_NO_DIR)],
            [seafileFileLine("%2Fdocs%2Fnone"), seafileDirLine("%2Fdocs%2Fnone")]);
    }
    return statMissing($b);
}

func testExistsMissing() {
    for (def b in BACKENDS) {
        def sc as Scenario init existsMissing($b);
        def r as Run init runOn($b, $sc, "exists", "/docs/none", "");
        succeeded($b, $sc, $r);
        testing.assertFalse($r.out.flag);
    }
}

# --- listDir ----------------------------------------------------------------

/**
 * `listDir` of `/docs`: the file `a.txt` and the folder `sub`, listed in the
 * other order.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func listDocs(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [
                    ok('{"files":[' + koofrFile("sub", true) + "," + koofrFile("a.txt", false) +
                        ']}')
                ],
                ["GET " + KF + "list?path=%2Fdocs"]);
        }
        when "seafile" {
            return scene(
                [
                    ok('{"dirent_list":[' + seafileItem("/docs", "sub", true) + "," +
                        seafileItem("/docs", "a.txt", false) + ']}')
                ],
                ["GET " + SF + "/dir/?p=%2Fdocs"]);
        }
        when "onedrive" {
            return scene(
                [
                    ok('{"value":[' + graphItem("/docs", "sub", true) + "," +
                        graphItem("/docs", "a.txt", false) + ']}')
                ],
                ["GET " + GR + "/docs:/children"]);
        }
        when "webdav" {
            return scene(
                [
                    multi([
                        davResource("/docs", true),
                        davResource("/docs/sub", true),
                        davResource("/docs/a.txt", false)
                    ])
                ],
                ["PROPFIND /dav/docs/"]);
        }
    }
    return scene(
        [
            listing(["docs/", "docs/a.txt", "docs/sub/", "docs/sub/b.txt", "docsx/c.txt", "z.txt"])
        ],
        ["GET /bkt?list-type=2&prefix=docs%2F"]);
}

func testListDir() {
    for (def b in BACKENDS) {
        def sc as Scenario init listDocs($b);
        def r as Run init runOn($b, $sc, "list", "/docs", "");
        succeeded($b, $sc, $r);
        testing.assertEqual($r.out.entries, [fileEntry("/docs/a.txt"), dirEntry($b, "/docs/sub")]);
    }
}

/**
 * `listDir` of `/docs/none`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func listMissing(b as string) {
    match ($b) {
        when "koofr" {
            return scene([answer(404, KOOFR_MISSING)], ["GET " + KF + "list?path=%2Fdocs%2Fnone"]);
        }
        when "seafile" {
            return scene([answer(404, SEAFILE_NO_DIR)], ["GET " + SF + "/dir/?p=%2Fdocs%2Fnone"]);
        }
        when "onedrive" {
            return scene([answer(404, GRAPH_MISSING)], ["GET " + GR + "/docs/none:/children"]);
        }
        when "webdav" { return scene([answer(404, "")], ["PROPFIND /dav/docs/none/"]); }
    }
    return scene([listing(["docs/a.txt"])], ["GET /bkt?list-type=2&prefix=docs%2Fnone%2F"]);
}

func testListMissingIs404() {
    for (def b in BACKENDS) {
        def sc as Scenario init listMissing($b);
        failedWith($b, $sc, runOn($b, $sc, "list", "/docs/none", ""), 404);
    }
}

func testS3ListRootAndPages() {
    def page1 as Reply init listing(["a.txt", "docs/b.txt"]);
    $page1.body = strings.replace(
        $page1.body,
        "<IsTruncated>false</IsTruncated>",
        "<IsTruncated>true</IsTruncated><NextContinuationToken>t+1/=</NextContinuationToken>");
    def sc as Scenario init scene(
        [$page1, listing(["docs/c.txt", "e.txt"])],
        ["GET /bkt?list-type=2", "GET /bkt?continuation-token=t%2B1%2F%3D&list-type=2"]);
    def r as Run init runOn("s3", $sc, "list", "/", "");
    succeeded("s3", $sc, $r);
    testing.assertEqual(
        $r.out.entries,
        [fileEntry("/a.txt"), dirEntry("s3", "/docs"), fileEntry("/e.txt")]);
}

func testS3ListRefusesAKeyItCannotName() {
    def sc as Scenario init scene(
        [listing(["docs//b.txt"])],
        ["GET /bkt?list-type=2&prefix=docs%2F"]);
    def r as Run init runOn("s3", $sc, "list", "/docs", "");
    failedWith("s3", $sc, $r, 0);
    testing.assertTrue(strings.contains($r.out.message, "not a path"));
}

func testS3ListRefusesAnObjectThatIsAlsoAFolder() {
    def sc as Scenario init scene(
        [listing(["docs/a", "docs/a/b.txt"])],
        ["GET /bkt?list-type=2&prefix=docs%2F"]);
    def r as Run init runOn("s3", $sc, "list", "/docs", "");
    failedWith("s3", $sc, $r, 0);
    testing.assertTrue(strings.contains($r.out.message, "both an object and a folder"));
}

# --- get --------------------------------------------------------------------

/**
 * `get` of `/docs/a.txt`, whose content is `hello`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func getFile(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [headed(200, {"Content-Type": "application/octet-stream"}, "hello")],
                ["GET /content" + KF + "get?path=%2Fdocs%2Fa.txt"]);
        }
        when "seafile" {
            return scene(
                [ok('"BASE/seafhttp/files/tok1/a.txt"'), ok("hello")],
                ["GET " + SF2 + "/file/?p=%2Fdocs%2Fa.txt", "GET /seafhttp/files/tok1/a.txt"]);
        }
        when "onedrive" {
            return scene(
                [headed(302, {"Location": "BASE/dl/a"}, ""), ok("hello")],
                ["GET " + GR + "/docs/a.txt:/content", "GET /dl/a"]);
        }
        when "webdav" { return scene([ok("hello")], ["GET /dav/docs/a.txt"]); }
    }
    return scene([s3Found(), ok("hello")], ["HEAD /bkt/docs/a.txt", "GET /bkt/docs/a.txt"]);
}

func testGet() {
    for (def b in BACKENDS) {
        def sc as Scenario init getFile($b);
        def r as Run init runOn($b, $sc, "get", "/docs/a.txt", "");
        succeeded($b, $sc, $r);
        testing.assertEqual([$b, $r.out.data], [$b, "hello"]);
    }
}

func testGetOverTheCapIsLimit() {
    for (def b in BACKENDS) {
        def sc as Scenario init getFile($b);
        if ($b == "s3") {
            # the HEAD tells the size; nothing is downloaded
            $sc = scene([s3Found()], ["HEAD /bkt/docs/a.txt"]);
        }
        def r as Run init runOn($b, $sc, "get", "/docs/a.txt", "3");
        testing.assertEqual([$b, $r.out.kind], [$b, "limit"]);
        testing.assertEqual($r.lines, lists.concat([$b], $sc.lines));
    }
}

func testGetNoLimit() {
    for (def b in BACKENDS) {
        def sc as Scenario init getFile($b);
        def r as Run init runOn($b, $sc, "get", "/docs/a.txt", convert.toString(math.MAX_INT));
        succeeded($b, $sc, $r);
        testing.assertEqual([$b, $r.out.data], [$b, "hello"]);
    }
}

func testGetMissingIs404() {
    def sc as Scenario init scene([answer(404, "")], ["HEAD /bkt/docs/none"]);
    failedWith("s3", $sc, runOn("s3", $sc, "get", "/docs/none", ""), 404);
    $sc = scene([answer(404, KOOFR_MISSING)], ["GET /content" + KF + "get?path=%2Fdocs%2Fnone"]);
    failedWith("koofr", $sc, runOn("koofr", $sc, "get", "/docs/none", ""), 404);
}

# --- put --------------------------------------------------------------------

/**
 * `put` of `hello` to `/docs/a.txt`, whose folder exists.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func putFile(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [ok(koofrFile("docs", true)), ok(koofrFile("a.txt", false))],
                [
                    koofrInfo("%2Fdocs"),
                    "POST /content" + KF +
                        "put?path=%2Fdocs&filename=a.txt&info=true&overwrite=true&autorename=false"
                ]);
        }
        when "seafile" {
            return scene(
                [
                    ok('"success"'),
                    ok('{"uploadedBytes":0}'),
                    ok('"BASE/seafhttp/upload-api/tok2"'),
                    ok('[{"name":"a.txt","id":"e1","size":5}]')
                ],
                [
                    "POST " + SF2 + "/dir/?p=%2Fdocs",
                    "GET " + SF + "/file-uploaded-bytes/?parent_dir=%2Fdocs&file_name=a.txt",
                    "GET " + SF2 + "/upload-link/?p=%2Fdocs",
                    "POST /seafhttp/upload-api/tok2?ret-json=1"
                ]);
        }
        when "onedrive" {
            return scene(
                [answer(201, graphItem("/docs", "a.txt", false))],
                ["PUT " + GR + "/docs/a.txt:/content?@microsoft.graph.conflictBehavior=replace"]);
        }
        when "webdav" { return scene([answer(201, "")], ["PUT /dav/docs/a.txt"]); }
    }
    return scene(
        [answer(S3_MISSING, ""), listing([]), ok("")],
        ["HEAD /bkt/docs", "GET /bkt?list-type=2&prefix=docs%2Fa.txt%2F", "PUT /bkt/docs/a.txt"]);
}

func testPut() {
    for (def b in BACKENDS) {
        def sc as Scenario init putFile($b);
        def r as Run init runOn($b, $sc, "put", "/docs/a.txt", "hello");
        succeeded($b, $sc, $r);
        testing.assertTrue(strings.contains($r.bodies[len($r.bodies) - 1], "hello"));
    }
}

func testPutAtTheTopMakesNoFolder() {
    def sc as Scenario init scene(
        [ok(koofrFile("a.txt", false))],
        [
            "POST /content" + KF +
                "put?path=%2F&filename=a.txt&info=true&overwrite=true&autorename=false"
        ]);
    succeeded("koofr", $sc, runOn("koofr", $sc, "put", "/a.txt", "hello"));
}

func testWebdavPutMakesAMissingFolder() {
    def sc as Scenario init scene(
        [answer(409, ""), answer(201, ""), answer(201, "")],
        ["PUT /dav/docs/a.txt", "MKCOL /dav/docs", "PUT /dav/docs/a.txt"]);
    succeeded("webdav", $sc, runOn("webdav", $sc, "put", "/docs/a.txt", "hello"));
}

func testPutRefusesAnotherName() {
    def sc as Scenario init scene(
        [ok(koofrFile("docs", true)), ok(koofrFile("a (1).txt", false))],
        [
            koofrInfo("%2Fdocs"),
            "POST /content" + KF +
                "put?path=%2Fdocs&filename=a.txt&info=true&overwrite=true&autorename=false"
        ]);
    failedWith("koofr", $sc, runOn("koofr", $sc, "put", "/docs/a.txt", "hello"), 409);
}

# OneDrive ignores case and keeps the name of the file it replaces.
func testOnedrivePutAcceptsAnotherCase() {
    def lines as list of string init [
        "PUT " + GR + "/docs/a.txt:/content?@microsoft.graph.conflictBehavior=replace"
    ];
    def sc as Scenario init scene([ok(graphItem("/docs", "A.TXT", false))], $lines);
    succeeded("onedrive", $sc, runOn("onedrive", $sc, "put", "/docs/a.txt", "hello"));
    $sc = scene([ok(graphItem("/docs", "a1.txt", false))], $lines);
    failedWith("onedrive", $sc, runOn("onedrive", $sc, "put", "/docs/a.txt", "hello"), 409);
}

# A key that is both an object and a folder would make its parent unlistable.
func testS3PutRefusesAFolderInTheWay() {
    def sc as Scenario init scene(
        [listing(["docs/a.txt"])],
        ["GET /bkt?list-type=2&prefix=docs%2F"]);
    def r as Run init runOn("s3", $sc, "put", "/docs", "hello");
    failedWith("s3", $sc, $r, 409);
    testing.assertEqual($r.out.message, 'cloudstorage: s3: "/docs" is a folder');
}

func testS3WritesRefuseAFileAmongTheParents() {
    def put as Scenario init scene(
        [answer(S3_MISSING, ""), s3Found()],
        ["HEAD /bkt/a/b", "HEAD /bkt/a"]);
    def r as Run init runOn("s3", $put, "put", "/a/b/c", "hello");
    failedWith("s3", $put, $r, 409);
    testing.assertEqual($r.out.message, 'cloudstorage: s3: "/a" is a file');
    def make as Scenario init scene(
        [answer(S3_MISSING, ""), answer(S3_MISSING, ""), s3Found()],
        ["HEAD /bkt/a/b/c", "HEAD /bkt/a/b", "HEAD /bkt/a"]);
    failedWith("s3", $make, runOn("s3", $make, "mkdirAll", "/a/b/c", ""), 409);
    for (def op in ["move", "copy"]) {
        def sc as Scenario init scene(
            [s3Found(), answer(S3_MISSING, ""), listing([]), s3Found()],
            [
                "HEAD /bkt/x",
                "HEAD /bkt/a/b",
                "GET /bkt?list-type=2&prefix=a%2Fb%2F",
                "HEAD /bkt/a"
            ]);
        failedWith("s3", $sc, runOn("s3", $sc, $op, "/x", "/a/b"), 409);
    }
}

func testS3WritesWithoutTheNameCheckOnlyWrite() {
    for (def op in ["put", "mkdirAll"]) {
        def fk as Fake init fake([answer(200, "")]);
        def s as Store init storeAt("s3", $fk.url);
        $s.skipS3NameCheck = true;
        def out as Outcome init act($s, $op, "/a/b", "hello");
        testing.assertEqual([$out.kind, $out.message], ["", ""]);
        def want as string init "PUT /bkt/a/b";
        if ($op == "mkdirAll") {
            $want = "PUT /bkt/a/b/";
        }
        testing.assertEqual(linesOf("s3", finish($fk)), ["s3", $want]);
    }
}

func testConnectTakesTheNameCheckOptionForS3Only() {
    def cfg as Config;
    $cfg.backend = "s3";
    $cfg.url = "https://s3.example.com";
    $cfg.region = "eu-central-1";
    $cfg.space = "bkt";
    testing.assertFalse(connect($cfg).skipS3NameCheck);
    $cfg.skipS3NameCheck = true;
    $cfg.root = "/x";
    testing.assertTrue(connect($cfg).skipS3NameCheck);
    def dav as Config;
    $dav.backend = "webdav";
    $dav.url = "https://dav.example.com";
    $dav.skipS3NameCheck = true;
    testing.assertEqual(
        refusedConfig($dav),
        [
            ERROR_KIND,
            "webdav",
            "cloudstorage: Config.skipS3NameCheck is not used by webdav; leave it false"
        ]);
}

func testOnedriveLargePutGoesThroughASession() {
    def kib as list of string init [];
    for (def i in 0..1024) {
        $kib[] = "x";
    }
    def big as list of string init [];
    for (def i in 0..4097) {
        $big[] = strings.join($kib, "");
    }
    def sc as Scenario init scene(
        [
            ok('{"uploadUrl":"BASE/up/1","expirationDateTime":"2026-12-10T10:00:00Z",' +
                '"nextExpectedRanges":["0-"]}'),
            answer(201, graphItem("/docs", "big.bin", false))
        ],
        ["POST " + GR + "/docs/big.bin:/createUploadSession", "PUT /up/1"]);
    def r as Run init runOn("onedrive", $sc, "put", "/docs/big.bin", strings.join($big, ""));
    succeeded("onedrive", $sc, $r);
    testing.assertEqual(len($r.bodies[1]), 4097 * 1024);
}

# --- mkdirAll ---------------------------------------------------------------

/**
 * `mkdirAll` of `/docs/new`, where `/docs` exists.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func mkdirNew(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [
                    answer(404, KOOFR_MISSING),
                    ok(koofrFile("docs", true)),
                    ok(koofrFile("new", true))
                ],
                [
                    koofrInfo("%2Fdocs%2Fnew"),
                    koofrInfo("%2Fdocs"),
                    "POST " + KF + "folder?path=%2Fdocs"
                ]);
        }
        when "seafile" { return scene([ok(SUCCESS)], ["POST " + SF2 + "/dir/?p=%2Fdocs%2Fnew"]); }
        when "onedrive" {
            return scene(
                [
                    answer(404, GRAPH_MISSING),
                    ok(graphItem("/", "docs", true)),
                    answer(201, graphItem("/docs", "new", true))
                ],
                [
                    "GET " + GR + "/docs/new",
                    "GET " + GR + "/docs",
                    "POST /v1.0/me/drive/items/id-docs/children"
                ]);
        }
        when "webdav" {
            return scene(
                [answer(405, ""), multi([davResource("/docs", true)]), answer(201, "")],
                ["MKCOL /dav/docs", "PROPFIND /dav/docs", "MKCOL /dav/docs/new"]);
        }
    }
    return scene(
        [answer(S3_MISSING, ""), answer(S3_MISSING, ""), ok("")],
        ["HEAD /bkt/docs/new", "HEAD /bkt/docs", "PUT /bkt/docs/new/"]);
}

func testMkdirAll() {
    for (def b in BACKENDS) {
        def sc as Scenario init mkdirNew($b);
        succeeded($b, $sc, runOn($b, $sc, "mkdirAll", "/docs/new", ""));
    }
}

func testMkdirAllRootSendsNothing() {
    for (def b in BACKENDS) {
        succeeded($b, scene([], []), runOn($b, scene([], []), "mkdirAll", "/", ""));
    }
}

func testS3MkdirAllRefusesAFile() {
    def sc as Scenario init scene([s3Found()], ["HEAD /bkt/docs/a.txt"]);
    failedWith("s3", $sc, runOn("s3", $sc, "mkdirAll", "/docs/a.txt", ""), 409);
}

# --- remove -----------------------------------------------------------------

/**
 * `remove` of the file `/docs/a.txt`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func removeFile(b as string) {
    match ($b) {
        when "koofr" { return scene([ok("")], ["DELETE " + KF + "remove?path=%2Fdocs%2Fa.txt"]); }
        when "seafile" {
            return scene(
                [ok(seafileItem("/docs", "a.txt", false)), ok('{"success":true}')],
                [seafileFileLine("%2Fdocs%2Fa.txt"), "DELETE /api/v2.1/repos/batch-delete-item/"]);
        }
        when "onedrive" { return scene([answer(204, "")], ["DELETE " + GR + "/docs/a.txt"]); }
        when "webdav" { return scene([answer(204, "")], ["DELETE /dav/docs/a.txt"]); }
    }
    return scene([s3Found(), answer(204, "")], ["HEAD /bkt/docs/a.txt", "DELETE /bkt/docs/a.txt"]);
}

func testRemove() {
    for (def b in BACKENDS) {
        def sc as Scenario init removeFile($b);
        succeeded($b, $sc, runOn($b, $sc, "remove", "/docs/a.txt", ""));
    }
}

/**
 * `remove` of `/docs/none`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func removeMissing(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [answer(404, KOOFR_MISSING)],
                ["DELETE " + KF + "remove?path=%2Fdocs%2Fnone"]);
        }
        when "seafile" { return existsMissing($b); }
        when "onedrive" {
            return scene([answer(404, GRAPH_MISSING)], ["DELETE " + GR + "/docs/none"]);
        }
        when "webdav" { return scene([answer(404, "")], ["DELETE /dav/docs/none"]); }
    }
    return scene(
        [answer(S3_MISSING, ""), listing(["docs/a.txt"])],
        ["HEAD /bkt/docs/none", "GET /bkt?list-type=2&prefix=docs%2Fnone%2F"]);
}

func testRemoveMissingIs404() {
    for (def b in BACKENDS) {
        def sc as Scenario init removeMissing($b);
        failedWith($b, $sc, runOn($b, $sc, "remove", "/docs/none", ""), 404);
    }
}

func testS3RemoveFolderDeletesEveryObjectInIt() {
    def sc as Scenario init scene(
        [
            answer(S3_MISSING, ""),
            listing(["docs/", "docs/a.txt", "docs/sub/b.txt", "docsx/c.txt"]),
            answer(204, ""),
            answer(204, ""),
            answer(204, "")
        ],
        [
            "HEAD /bkt/docs",
            "GET /bkt?list-type=2&prefix=docs%2F",
            "DELETE /bkt/docs/",
            "DELETE /bkt/docs/a.txt",
            "DELETE /bkt/docs/sub/b.txt"
        ]);
    succeeded("s3", $sc, runOn("s3", $sc, "remove", "/docs", ""));
}

# --- move and copy ----------------------------------------------------------

/**
 * `move` of `/docs/a.txt` to `/arch/b.txt`: another folder, which exists,
 * and another name.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func moveFile(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [
                    ok(koofrFile("a.txt", false)),
                    answer(404, KOOFR_MISSING),
                    ok(koofrFile("arch", true)),
                    ok('{"name":"b.txt"}')
                ],
                [
                    koofrInfo("%2Fdocs%2Fa.txt"),
                    koofrInfo("%2Farch%2Fb.txt"),
                    koofrInfo("%2Farch"),
                    "PUT " + KF + "move?path=%2Fdocs%2Fa.txt"
                ]);
        }
        when "seafile" {
            return scene(
                [
                    ok(seafileItem("/docs", "a.txt", false)),
                    answer(404, SEAFILE_NO_FILE),
                    answer(404, SEAFILE_NO_DIR),
                    ok('"success"'),
                    answer(404, SEAFILE_NO_FILE),
                    answer(404, SEAFILE_NO_DIR),
                    ok('{"obj_name":"b.txt"}'),
                    ok('{"success":true}')
                ],
                [
                    seafileFileLine("%2Fdocs%2Fa.txt"),
                    seafileFileLine("%2Farch%2Fb.txt"),
                    seafileDirLine("%2Farch%2Fb.txt"),
                    "POST " + SF2 + "/dir/?p=%2Farch",
                    seafileFileLine("%2Fdocs%2Fb.txt"),
                    seafileDirLine("%2Fdocs%2Fb.txt"),
                    "POST " + SF + "/file/?p=%2Fdocs%2Fa.txt",
                    "POST /api/v2.1/repos/sync-batch-move-item/"
                ]);
        }
        when "onedrive" {
            return scene(
                [
                    ok(graphItem("/docs", "a.txt", false)),
                    answer(404, GRAPH_MISSING),
                    ok(graphItem("/", "arch", true)),
                    ok(graphItem("/", "arch", true)),
                    ok(graphItem("/arch", "b.txt", false))
                ],
                [
                    "GET " + GR + "/docs/a.txt",
                    "GET " + GR + "/arch/b.txt",
                    "GET " + GR + "/arch",
                    "GET " + GR + "/arch",
                    "PATCH " + GR + "/docs/a.txt"
                ]);
        }
        when "webdav" {
            return scene(
                [
                    multi([davResource("/docs/a.txt", false)]),
                    answer(404, ""),
                    answer(405, ""),
                    multi([davResource("/arch", true)]),
                    answer(201, "")
                ],
                [
                    "PROPFIND /dav/docs/a.txt",
                    "PROPFIND /dav/arch/b.txt",
                    "MKCOL /dav/arch",
                    "PROPFIND /dav/arch",
                    "MOVE /dav/docs/a.txt -> /dav/arch/b.txt"
                ]);
        }
    }
    return scene(
        [
            s3Found(),
            answer(S3_MISSING, ""),
            listing(["docs/a.txt"]),
            answer(S3_MISSING, ""),
            s3Found(),
            ok("<CopyObjectResult><ETag>e1</ETag></CopyObjectResult>"),
            answer(204, "")
        ],
        [
            "HEAD /bkt/docs/a.txt",
            "HEAD /bkt/arch/b.txt",
            "GET /bkt?list-type=2&prefix=arch%2Fb.txt%2F",
            "HEAD /bkt/arch",
            "HEAD /bkt/docs/a.txt",
            "PUT /bkt/arch/b.txt <- /bkt/docs/a.txt",
            "DELETE /bkt/docs/a.txt"
        ]);
}

func testMove() {
    for (def b in BACKENDS) {
        def sc as Scenario init moveFile($b);
        succeeded($b, $sc, runOn($b, $sc, "move", "/docs/a.txt", "/arch/b.txt"));
    }
}

/**
 * `copy` of `/docs/a.txt` to `/docs/b.txt`, in its own folder.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func copyFile(b as string) {
    match ($b) {
        when "koofr" {
            return scene(
                [
                    ok(koofrFile("a.txt", false)),
                    answer(404, KOOFR_MISSING),
                    ok(koofrFile("docs", true)),
                    ok('{"name":"b.txt"}')
                ],
                [
                    koofrInfo("%2Fdocs%2Fa.txt"),
                    koofrInfo("%2Fdocs%2Fb.txt"),
                    koofrInfo("%2Fdocs"),
                    "PUT " + KF + "copy?path=%2Fdocs%2Fa.txt"
                ]);
        }
        when "seafile" {
            return scene(
                [
                    ok(seafileItem("/docs", "a.txt", false)),
                    answer(404, SEAFILE_NO_FILE),
                    answer(404, SEAFILE_NO_DIR),
                    ok('"success"'),
                    ok('{"obj_name":".cloudstorage-X"}'),
                    ok('{"success":true}'),
                    ok('{"obj_name":"b.txt"}'),
                    ok('{"success":true}'),
                    ok('{"success":true}')
                ],
                [
                    seafileFileLine("%2Fdocs%2Fa.txt"),
                    seafileFileLine("%2Fdocs%2Fb.txt"),
                    seafileDirLine("%2Fdocs%2Fb.txt"),
                    "POST " + SF2 + "/dir/?p=%2Fdocs",
                    "POST " + SF + "/dir/?p=%2Fdocs%2F.cloudstorage-X",
                    "POST /api/v2.1/repos/sync-batch-copy-item/",
                    "POST " + SF + "/file/?p=%2Fdocs%2F.cloudstorage-X%2Fa.txt",
                    "POST /api/v2.1/repos/sync-batch-move-item/",
                    "DELETE /api/v2.1/repos/batch-delete-item/"
                ]);
        }
        when "onedrive" {
            return scene(
                [
                    ok(graphItem("/docs", "a.txt", false)),
                    answer(404, GRAPH_MISSING),
                    ok(graphItem("/", "docs", true)),
                    ok(graphItem("/", "docs", true)),
                    headed(202, {"Location": "BASE/monitor/1"}, ""),
                    ok('{"status":"completed","percentageComplete":100,"resourceId":"id-b"}')
                ],
                [
                    "GET " + GR + "/docs/a.txt",
                    "GET " + GR + "/docs/b.txt",
                    "GET " + GR + "/docs",
                    "GET " + GR + "/docs",
                    "POST " + GR + "/docs/a.txt:/copy",
                    "GET /monitor/1"
                ]);
        }
        when "webdav" {
            return scene(
                [
                    multi([davResource("/docs/a.txt", false)]),
                    answer(404, ""),
                    answer(405, ""),
                    multi([davResource("/docs", true)]),
                    answer(201, "")
                ],
                [
                    "PROPFIND /dav/docs/a.txt",
                    "PROPFIND /dav/docs/b.txt",
                    "MKCOL /dav/docs",
                    "PROPFIND /dav/docs",
                    "COPY /dav/docs/a.txt -> /dav/docs/b.txt"
                ]);
        }
    }
    return scene(
        [
            s3Found(),
            answer(S3_MISSING, ""),
            listing(["docs/a.txt"]),
            answer(S3_MISSING, ""),
            s3Found(),
            ok("<CopyObjectResult><ETag>e1</ETag></CopyObjectResult>")
        ],
        [
            "HEAD /bkt/docs/a.txt",
            "HEAD /bkt/docs/b.txt",
            "GET /bkt?list-type=2&prefix=docs%2Fb.txt%2F",
            "HEAD /bkt/docs",
            "HEAD /bkt/docs/a.txt",
            "PUT /bkt/docs/b.txt <- /bkt/docs/a.txt"
        ]);
}

func testCopy() {
    for (def b in BACKENDS) {
        def sc as Scenario init copyFile($b);
        succeeded($b, $sc, runOn($b, $sc, "copy", "/docs/a.txt", "/docs/b.txt"));
    }
}

/**
 * `move` onto `/docs/b.txt`, which exists.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func moveOntoAFile(b as string) {
    def found as Scenario init statFile($b);
    def target as Scenario init statFile($b);
    $target.lines = [strings.replace($target.lines[0], "a.txt", "b.txt")];
    return scene(
        lists.concat($found.replies, $target.replies),
        lists.concat($found.lines, $target.lines));
}

func testMoveOntoAnExistingTargetIs409() {
    for (def b in BACKENDS) {
        def sc as Scenario init moveOntoAFile($b);
        failedWith($b, $sc, runOn($b, $sc, "move", "/docs/a.txt", "/docs/b.txt"), 409);
        failedWith($b, $sc, runOn($b, $sc, "copy", "/docs/a.txt", "/docs/b.txt"), 409);
    }
}

func testMoveOfAMissingSourceIs404() {
    for (def b in BACKENDS) {
        def sc as Scenario init existsMissing($b);
        failedWith($b, $sc, runOn($b, $sc, "move", "/docs/none", "/docs/b.txt"), 404);
    }
}

func testSeafileMoveInPlaceIsARename() {
    def sc as Scenario init scene(
        [
            ok(seafileItem("/docs", "a.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('"success"'),
            ok('{"obj_name":"b.txt"}')
        ],
        [
            seafileFileLine("%2Fdocs%2Fa.txt"),
            seafileFileLine("%2Fdocs%2Fb.txt"),
            seafileDirLine("%2Fdocs%2Fb.txt"),
            "POST " + SF2 + "/dir/?p=%2Fdocs",
            "POST " + SF + "/file/?p=%2Fdocs%2Fa.txt"
        ]);
    succeeded("seafile", $sc, runOn("seafile", $sc, "move", "/docs/a.txt", "/docs/b.txt"));
}

func testSeafileMoveKeepingTheNameIsOneRequest() {
    def sc as Scenario init scene(
        [
            ok(seafileItem("/docs", "a.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('"success"'),
            ok('{"success":true}')
        ],
        [
            seafileFileLine("%2Fdocs%2Fa.txt"),
            seafileFileLine("%2Farch%2Fa.txt"),
            seafileDirLine("%2Farch%2Fa.txt"),
            "POST " + SF2 + "/dir/?p=%2Farch",
            "POST /api/v2.1/repos/sync-batch-move-item/"
        ]);
    def r as Run init runOn("seafile", $sc, "move", "/docs/a.txt", "/arch/a.txt");
    succeeded("seafile", $sc, $r);
    testing.assertTrue(strings.contains($r.bodies[4], '"dst_parent_dir":"/arch"'));
}

func testSeafileMoveRenamesAfterWhenTheNewNameIsTakenAtTheSource() {
    def sc as Scenario init scene(
        [
            ok(seafileItem("/docs", "a.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('"success"'),
            ok(seafileItem("/docs", "b.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('{"success":true}'),
            ok('{"obj_name":"b.txt"}')
        ],
        [
            seafileFileLine("%2Fdocs%2Fa.txt"),
            seafileFileLine("%2Farch%2Fb.txt"),
            seafileDirLine("%2Farch%2Fb.txt"),
            "POST " + SF2 + "/dir/?p=%2Farch",
            seafileFileLine("%2Fdocs%2Fb.txt"),
            seafileFileLine("%2Farch%2Fa.txt"),
            seafileDirLine("%2Farch%2Fa.txt"),
            "POST /api/v2.1/repos/sync-batch-move-item/",
            "POST " + SF + "/file/?p=%2Farch%2Fa.txt"
        ]);
    succeeded("seafile", $sc, runOn("seafile", $sc, "move", "/docs/a.txt", "/arch/b.txt"));
}

func testSeafileMoveRefusesWhenBothNamesAreTaken() {
    def sc as Scenario init scene(
        [
            ok(seafileItem("/docs", "a.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('"success"'),
            ok(seafileItem("/docs", "b.txt", false)),
            ok(seafileItem("/arch", "a.txt", false))
        ],
        [
            seafileFileLine("%2Fdocs%2Fa.txt"),
            seafileFileLine("%2Farch%2Fb.txt"),
            seafileDirLine("%2Farch%2Fb.txt"),
            "POST " + SF2 + "/dir/?p=%2Farch",
            seafileFileLine("%2Fdocs%2Fb.txt"),
            seafileFileLine("%2Farch%2Fa.txt")
        ]);
    failedWith("seafile", $sc, runOn("seafile", $sc, "move", "/docs/a.txt", "/arch/b.txt"), 409);
}

func testSeafileCopyDropsTheStageWhenTheRenameGoesWrong() {
    def sc as Scenario init scene(
        [
            ok(seafileItem("/docs", "a.txt", false)),
            answer(404, SEAFILE_NO_FILE),
            answer(404, SEAFILE_NO_DIR),
            ok('"success"'),
            ok('{"obj_name":".cloudstorage-X"}'),
            ok('{"success":true}'),
            ok('{"obj_name":"b (1).txt"}'),
            ok('{"success":true}')
        ],
        [
            seafileFileLine("%2Fdocs%2Fa.txt"),
            seafileFileLine("%2Fdocs%2Fb.txt"),
            seafileDirLine("%2Fdocs%2Fb.txt"),
            "POST " + SF2 + "/dir/?p=%2Fdocs",
            "POST " + SF + "/dir/?p=%2Fdocs%2F.cloudstorage-X",
            "POST /api/v2.1/repos/sync-batch-copy-item/",
            "POST " + SF + "/file/?p=%2Fdocs%2F.cloudstorage-X%2Fa.txt",
            "DELETE /api/v2.1/repos/batch-delete-item/"
        ]);
    failedWith("seafile", $sc, runOn("seafile", $sc, "copy", "/docs/a.txt", "/docs/b.txt"), 409);
}

func testS3MoveFolderCopiesThenDeletesEveryObject() {
    def keys as list of string init ["docs/", "docs/a.txt", "docs/sub/b.txt", "docsx/c.txt"];
    def sc as Scenario init scene(
        [
            answer(S3_MISSING, ""),
            listing($keys),
            answer(S3_MISSING, ""),
            listing($keys),
            answer(S3_MISSING, ""),
            listing($keys),
            ok("<CopyObjectResult/>"),
            ok("<CopyObjectResult/>"),
            ok("<CopyObjectResult/>"),
            answer(204, ""),
            answer(204, ""),
            answer(204, "")
        ],
        [
            "HEAD /bkt/docs",
            "GET /bkt?list-type=2&prefix=docs%2F",
            "HEAD /bkt/arch",
            "GET /bkt?list-type=2&prefix=arch%2F",
            "HEAD /bkt/docs",
            "GET /bkt?list-type=2&prefix=docs%2F",
            "PUT /bkt/arch/ <- /bkt/docs/",
            "PUT /bkt/arch/a.txt <- /bkt/docs/a.txt",
            "PUT /bkt/arch/sub/b.txt <- /bkt/docs/sub/b.txt",
            "DELETE /bkt/docs/",
            "DELETE /bkt/docs/a.txt",
            "DELETE /bkt/docs/sub/b.txt"
        ]);
    succeeded("s3", $sc, runOn("s3", $sc, "move", "/docs", "/arch"));
}

func testS3ACopyFailureStopsBeforeAnyDelete() {
    def sc as Scenario init scene(
        [
            s3Found(),
            answer(S3_MISSING, ""),
            listing(["docs/a.txt"]),
            answer(S3_MISSING, ""),
            s3Found(),
            answer(403, "<Error><Code>AccessDenied</Code><Message>no</Message></Error>")
        ],
        [
            "HEAD /bkt/docs/a.txt",
            "HEAD /bkt/arch/b.txt",
            "GET /bkt?list-type=2&prefix=arch%2Fb.txt%2F",
            "HEAD /bkt/arch",
            "HEAD /bkt/docs/a.txt",
            "PUT /bkt/arch/b.txt <- /bkt/docs/a.txt"
        ]);
    def r as Run init runOn("s3", $sc, "move", "/docs/a.txt", "/arch/b.txt");
    failedWith("s3", $sc, $r, 403);
    testing.assertEqual($r.out.message, "s3: HTTP 403: AccessDenied: no");
}

# --- roots ------------------------------------------------------------------

func testWithRootPrefixesPathsAndKeepsEntriesRelative() {
    for (def b in BACKENDS) {
        def sc as Scenario init listDocs($b);
        match ($b) {
            when "koofr" { $sc.lines = ["GET " + KF + "list?path=%2Fbase%2Fdocs"]; }
            when "seafile" {
                $sc = scene(
                    [
                        ok('{"dirent_list":[' + seafileItem("/base/docs", "sub", true) + "," +
                            seafileItem("/base/docs", "a.txt", false) + ']}')
                    ],
                    ["GET " + SF + "/dir/?p=%2Fbase%2Fdocs"]);
            }
            when "onedrive" { $sc.lines = ["GET " + GR + "/base/docs:/children"]; }
            when "webdav" {
                $sc = scene(
                    [
                        multi([
                            davResource("/base/docs", true),
                            davResource("/base/docs/sub", true),
                            davResource("/base/docs/a.txt", false)
                        ])
                    ],
                    ["PROPFIND /dav/base/docs/"]);
            }
            else {
                $sc = scene(
                    [listing(["base/docs/a.txt", "base/docs/sub/b.txt", "docs/x.txt"])],
                    ["GET /bkt?list-type=2&prefix=base%2Fdocs%2F"]);
            }
        }
        def fk as Fake init fake($sc.replies);
        def out as Outcome init act(withRoot(storeAt($b, $fk.url), "/base"), "list", "/docs", "");
        testing.assertEqual(linesOf($b, finish($fk)), lists.concat([$b], $sc.lines));
        testing.assertEqual([$b, $out.kind], [$b, ""]);
        testing.assertEqual($out.entries, [fileEntry("/docs/a.txt"), dirEntry($b, "/docs/sub")]);
    }
}

func testWithRootStatOfItsRootAsksTheBackend() {
    def sc as Scenario init scene([ok(koofrFile("base", true))], [koofrInfo("%2Fbase")]);
    def fk as Fake init fake($sc.replies);
    def out as Outcome init act(withRoot(storeAt("koofr", $fk.url), "/base"), "stat", "/", "");
    testing.assertEqual(linesOf("koofr", finish($fk)), lists.concat(["koofr"], $sc.lines));
    testing.assertEqual(
        $out.entry,
        Entry{path: "/", name: "", isDir: true, size: 0, modified: T, etag: ""});
}

# --- local checks -----------------------------------------------------------

func testBadPathsAreRefusedBeforeSending() {
    def s as Store init storeAt("webdav", "http://127.0.0.1:9");
    for (def p in ["", "docs", "/docs/", "/a//b", "/a/./b", "/a/../b", "/..", "/a\tb"]) {
        def out as Outcome init act($s, "stat", $p, "");
        testing.assertEqual([$p, $out.kind, convert.toString($out.status)], [$p, ERROR_KIND, "0"]);
        testing.assertTrue(strings.startsWith($out.message, "cloudstorage: a path starts with /"));
    }
}

func testTheRootIsRefusedWhereItMakesNoSense() {
    def s as Store init storeAt("webdav", "http://127.0.0.1:9");
    for (def op in ["get", "put", "remove"]) {
        def out as Outcome init act($s, $op, "/", "");
        testing.assertEqual([$op, $out.kind], [$op, ERROR_KIND]);
    }
    for (def pair in [["/", "/a"], ["/a", "/"], ["/a", "/a"], ["/a", "/a/b"]]) {
        def out as Outcome init act($s, "move", $pair[0], $pair[1]);
        testing.assertEqual([$pair[0], $pair[1], $out.kind], [$pair[0], $pair[1], ERROR_KIND]);
        $out = act($s, "copy", $pair[0], $pair[1]);
        testing.assertEqual([$pair[0], $pair[1], $out.kind], [$pair[0], $pair[1], ERROR_KIND]);
    }
}

func testANegativeCapIsRefused() {
    def out as Outcome init act(storeAt("webdav", "http://127.0.0.1:9"), "get", "/a", "-1");
    testing.assertEqual([$out.kind, convert.toString($out.status)], [ERROR_KIND, "0"]);
    testing.assertTrue(strings.contains($out.message, "maxBytes"));
}

func testAZeroStoreIsRefused() {
    def s as Store;
    for (def op in ["stat", "exists", "list", "get", "put", "mkdirAll", "remove"]) {
        def out as Outcome init act($s, $op, "/a", "");
        testing.assertEqual([$op, $out.kind, $out.backend], [$op, ERROR_KIND, ""]);
        testing.assertTrue(strings.contains($out.message, "no backend"));
    }
    def kind as string init "";
    try {
        withRoot($s, "/a");
    } catch (e) {
        $kind = $e.kind;
    }
    testing.assertEqual($kind, ERROR_KIND);
}

func testConstructorsRefuseAMissingSpace() {
    def kinds as list of string init [];
    try {
        fromKoofr(koofr.client("https://app.koofr.net"), "");
    } catch (e) {
        $kinds[] = $e.kind;
    }
    try {
        fromS3(s3.connect("https://s3.example.com", "r", "k", "s"), "");
    } catch (e) {
        $kinds[] = $e.kind;
    }
    try {
        fromSeafile(seafile.withToken(seafile.client("https://sf.example.com"), "t"), "");
    } catch (e) {
        $kinds[] = $e.kind;
    }
    testing.assertEqual($kinds, [ERROR_KIND, ERROR_KIND, ERROR_KIND]);
    def tokenOnly as Store init fromSeafile(
        seafile.withRepoToken(seafile.client("https://sf.example.com"), LIB, "t"),
        "");
    testing.assertEqual($tokenOnly.backend, "seafile");
}

# --- connect ----------------------------------------------------------------

/**
 * `connect`, failing the test (and stopping the fake) when it throws.
 *
 * @param cfg {Config} the configuration
 * @param fk {Fake} the fake to stop on failure
 * @return {Store} the store
 */
func connected(cfg as Config, fk as Fake) {
    def s as Store;
    try {
        $s = connect($cfg);
    } catch (e) {
        finish($fk);
        throw $e;
    }
    return $s;
}

/**
 * The kind and message of a `connect` that should fail.
 *
 * @param cfg {Config} the configuration
 * @return {list of string} the kind, the backend and the message
 */
func refusedConfig(cfg as Config) {
    try {
        connect($cfg);
    } catch (e) {
        return [$e.kind, $e.backend, $e.message];
    }
    return ["", "", ""];
}

func testConnectRefusesBadConfigs() {
    def cfg as Config;
    $cfg.backend = "dropbox";
    def got as list of string init refusedConfig($cfg);
    testing.assertEqual($got[..2], [ERROR_KIND, ""]);
    testing.assertTrue(strings.contains(
        $got[2],
        "a backend is one of koofr, seafile, onedrive, webdav, s3"));
    $cfg.backend = "webdav";
    $got = refusedConfig($cfg);
    testing.assertEqual($got, [ERROR_KIND, "webdav", "cloudstorage: webdav needs Config.url"]);
    $cfg.url = "https://dav.example.com";
    $cfg.region = "eu-central-1";
    $got = refusedConfig($cfg);
    testing.assertEqual(
        $got,
        [ERROR_KIND, "webdav", "cloudstorage: Config.region is not used by webdav; leave it \"\""]);
    $cfg.backend = "s3";
    $cfg.space = "";
    $got = refusedConfig($cfg);
    testing.assertEqual($got, [ERROR_KIND, "s3", "cloudstorage: s3 needs Config.space"]);
    $cfg.backend = "onedrive";
    $cfg.url = "";
    $got = refusedConfig($cfg);
    testing.assertEqual(
        $got,
        [
            ERROR_KIND,
            "onedrive",
            "cloudstorage: Config.region is not used by onedrive; leave it \"\""
        ]);
    $cfg.backend = "s3";
    $cfg.url = "https://s3.example.com/path";
    $cfg.space = "bkt";
    $got = refusedConfig($cfg);
    testing.assertEqual($got[..2], [ERROR_KIND, "s3"]);
    testing.assertTrue(strings.startsWith($got[2], "s3: "));
}

func testConnectWebdavAndS3SendNothingThemselves() {
    def sc as Scenario init statFile("webdav");
    def fk as Fake init fake($sc.replies);
    def cfg as Config;
    $cfg.backend = "webdav";
    $cfg.url = $fk.url + "/dav";
    $cfg.user = "alice";
    $cfg.secret = "pw";
    def out as Outcome init act(connected($cfg, $fk), "stat", "/docs/a.txt", "");
    testing.assertEqual(linesOf("webdav", finish($fk)), lists.concat(["webdav"], $sc.lines));
    testing.assertEqual($out.entry, fileEntry("/docs/a.txt"));

    $sc = statFile("s3");
    $fk = fake($sc.replies);
    $cfg = Config{
        backend: "s3",
        url: $fk.url,
        user: "AKIDEXAMPLE",
        secret: "secret",
        space: "bkt",
        region: "us-east-1",
        tenant: "",
        clientId: "",
        tokenFile: "",
        root: "/"
    };
    $out = act(connected($cfg, $fk), "stat", "/docs/a.txt", "");
    testing.assertEqual(linesOf("s3", finish($fk)), lists.concat(["s3"], $sc.lines));
    testing.assertEqual($out.entry, fileEntry("/docs/a.txt"));
}

func testConnectKoofrFindsThePrimaryMount() {
    def fk as Fake init fake([
        ok('{"mounts":[{"id":"m0","name":"Dropbox","isPrimary":false},' +
            '{"id":"m1","name":"Koofr","isPrimary":true}]}'),
        ok(koofrFile("a.txt", false))
    ]);
    def cfg as Config;
    $cfg.backend = "koofr";
    $cfg.url = $fk.url;
    $cfg.user = "a@example.com";
    $cfg.secret = "app-password";
    $cfg.root = "/base";
    def s as Store init connected($cfg, $fk);
    def out as Outcome init act($s, "stat", "/a.txt", "");
    testing.assertEqual(
        linesOf("koofr", finish($fk)),
        ["koofr", "GET /api/v2.1/mounts", koofrInfo("%2Fbase%2Fa.txt")]);
    testing.assertEqual([$s.mount, $s.root], ["m1", "/base"]);
    testing.assertEqual($out.entry, fileEntry("/a.txt"));
}

func testConnectSeafileLogsIn() {
    def fk as Fake init fake([ok('{"token":"tok9"}')]);
    def cfg as Config;
    $cfg.backend = "seafile";
    $cfg.url = $fk.url;
    $cfg.user = "a@example.com";
    $cfg.secret = "password";
    $cfg.space = LIB;
    def s as Store init connected($cfg, $fk);
    testing.assertEqual(linesOf("seafile", finish($fk)), ["seafile", "POST /api2/auth-token/"]);
    testing.assertEqual([$s.seafile.token, $s.library], ["tok9", LIB]);
}

func testConnectOnedriveReadsTheTokenFile() {
    def dir as string init fs.makeTempDir("", "cs-test-");
    defer fs.removeAll($dir);
    oauth.save($dir + "/token.json", token());
    def sc as Scenario init scene(
        [ok(graphItem("/docs", "a.txt", false))],
        ["GET /v1.0/drives/d1/root:/docs/a.txt"]);
    def fk as Fake init fake($sc.replies);
    def cfg as Config;
    $cfg.backend = "onedrive";
    $cfg.url = $fk.url + "/v1.0";
    $cfg.tenant = "consumers";
    $cfg.clientId = "cid";
    $cfg.tokenFile = $dir + "/token.json";
    $cfg.space = "d1";
    def out as Outcome init act(connected($cfg, $fk), "stat", "/docs/a.txt", "");
    testing.assertEqual(linesOf("onedrive", finish($fk)), lists.concat(["onedrive"], $sc.lines));
    testing.assertEqual($out.entry, fileEntry("/docs/a.txt"));
}

# --- errors -----------------------------------------------------------------

/**
 * A 403 to `stat` of `/docs/a.txt`.
 *
 * @param b {string} the backend
 * @return {Scenario} the scenario
 */
func statForbidden(b as string) {
    def sc as Scenario init statFile($b);
    match ($b) {
        when "koofr" { $sc.replies = [answer(403, KOOFR_FORBIDDEN)]; }
        when "seafile" { $sc.replies = [answer(403, '{"error_msg":"Permission denied."}')]; }
        when "onedrive" {
            $sc.replies = [answer(403, '{"error":{"code":"accessDenied","message":"no"}}')];
        }
        else { $sc.replies = [answer(403, "")]; }
    }
    return $sc;
}

func testBackendRefusalsKeepTheirMessageAndStatus() {
    for (def b in BACKENDS) {
        def sc as Scenario init statForbidden($b);
        def r as Run init runOn($b, $sc, "stat", "/docs/a.txt", "");
        failedWith($b, $sc, $r, 403);
        testing.assertTrue(strings.startsWith($r.out.message, $b + ": "));
    }
}

func testNetworkFailuresPassThrough() {
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def url as string init "http://" + httpd.address($srv);
    httpd.shutdown($srv);
    for (def b in BACKENDS) {
        def out as Outcome init act(storeAt($b, $url), "stat", "/docs/a.txt", "");
        testing.assertEqual([$b, $out.kind], [$b, "net"]);
    }
}

func testOtherKindsAreWrappedWithTheBackend() {
    # an expired token whose refresh the identity platform refuses: "oauth"
    def fk as Fake init fake([
        answer(400, '{"error":"invalid_grant","error_description":"expired"}')
    ]);
    def t as oauth.Token init token();
    $t.expiresAt = 1;
    def c as onedrive.Client init onedrive.client(
        onedrive.configAt($fk.url, "common", "cid", "", onedrive.SCOPE_FILES),
        $t);
    def out as Outcome init act(
        fromOnedrive(onedrive.withGraphUrl($c, $fk.url + "/v1.0")),
        "stat",
        "/docs/a.txt",
        "");
    finish($fk);
    testing.assertEqual([$out.kind, $out.backend], [ERROR_KIND, "onedrive"]);
    testing.assertTrue(strings.startsWith($out.message, "onedrive: oauth: "));
}

# An S3 object past the s3 module's own 64 MiB default: with maxBytes
# math.MAX_INT the deck passes that cap on, so the whole object comes back
# rather than a "limit" from the module.
func testS3GetPastSixtyFourMiB() {
    def big as string init strings.replicate("x", 64 * 1024 * 1024 + 1);
    def sc as Scenario init scene(
        [
            headed(200, {"ETag": "e1", "Content-Length": convert.toString(len($big))}, ""),
            ok($big)
        ],
        ["HEAD /bkt/docs/a.txt", "GET /bkt/docs/a.txt"]);
    def r as Run init runOn("s3", $sc, "get", "/docs/a.txt", convert.toString(math.MAX_INT));
    testing.assertEqual([$r.out.kind, $r.out.message], ["", ""]);
    testing.assertEqual(len($r.out.data), 64 * 1024 * 1024 + 1);
}

# A folder listing asks the server for that folder's keys only, and every
# further page asks again with the same prefix and the continuation token.
func testS3ListAsksForTheFolderOnEveryPage() {
    def page1 as Reply init listing(["docs/a.txt"]);
    $page1.body = strings.replace(
        $page1.body,
        "<IsTruncated>false</IsTruncated>",
        "<IsTruncated>true</IsTruncated><NextContinuationToken>t2</NextContinuationToken>");
    def sc as Scenario init scene(
        [$page1, listing(["docs/b.txt"])],
        [
            "GET /bkt?list-type=2&prefix=docs%2F",
            "GET /bkt?continuation-token=t2&list-type=2&prefix=docs%2F"
        ]);
    def r as Run init runOn("s3", $sc, "list", "/docs", "");
    succeeded("s3", $sc, $r);
    testing.assertEqual($r.out.entries, [fileEntry("/docs/a.txt"), fileEntry("/docs/b.txt")]);
}

# A name the server lists is one path segment, or it would lead elsewhere.
func testListRefusesANameThatIsNoSegment() {
    for (def name in ["..", "a/b"]) {
        def sc as Scenario init scene(
            [
                ok('{"dirent_list":[' + seafileItem("/docs", $name, false) + ']}')
            ],
            ["GET " + SF + "/dir/?p=%2Fdocs"]);
        def r as Run init runOn("seafile", $sc, "list", "/docs", "");
        failedWith("seafile", $sc, $r, 0);
        testing.assertContains($r.out.message, "not a file name");
        if ($name != "..") {
            # the onedrive deck itself refuses the item
            continue;
        }
        def g as Scenario init scene(
            [ok('{"value":[' + graphItem("/docs", $name, false) + ']}')],
            ["GET " + GR + "/docs:/children"]);
        $r = runOn("onedrive", $g, "list", "/docs", "");
        failedWith("onedrive", $g, $r, 0);
        testing.assertContains($r.out.message, "not a file name");
    }
}

# The objects of many pages cost one copy each, not one per page.
func testS3ListingOfManyPagesIsLinear() {
    def keys as list of string init [];
    for (def i in 0..100) {
        $keys[] = "docs/" + convert.toString($i);
    }
    def last as Reply init listing($keys);
    def more as Reply init $last;
    $more.body = strings.replace(
        $more.body,
        "<IsTruncated>false</IsTruncated>",
        "<IsTruncated>true</IsTruncated><NextContinuationToken>t</NextContinuationToken>");
    def replies as list of Reply init [];
    for (def i in 0..199) {
        $replies[] = $more;
    }
    $replies[] = $last;
    def fk as Fake init fake($replies);
    def s as Store init storeAt("s3", $fk.url);
    # in a task, so the budget does not reach the other tests
    def run as task of int init spawn {
        task.setAllocBudget(200000000);
        return len(s3Objects($s, "docs/"));
    };
    testing.assertEqual(task.wait($run), 20000);
    finish($fk);
}
