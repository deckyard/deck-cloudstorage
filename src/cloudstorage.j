# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: net

/**
 * One file API over Koofr, Seafile, OneDrive, WebDAV and S3: `put`, `get`,
 * `listDir`, `stat`, `exists`, `mkdirAll`, `remove`, `move` and `copy`.
 *
 * A `Store` holds the client of one backend (the `@deckyard/koofr`,
 * `@deckyard/seafile` and `@deckyard/onedrive` decks, the bundled `webdav`
 * and `s3` modules) and every verb runs on whichever backend it holds. Paths
 * are absolute in the store (`/docs/a.txt`, `/` for its root); a store may
 * be rooted at a folder of its backend (`withRoot`). The verbs behave the
 * same on every backend: `put` replaces a file and makes missing folders,
 * `move` and `copy` refuse an existing target, `remove` takes a folder with
 * everything in it, and a missing path is HTTP status 404.
 *
 * Every failure is a `CloudstorageError` (kind `"cloudstorage"`) naming the
 * backend and the HTTP status, except the generic kinds `"limit"`,
 * `"timeout"`, `"closed"`, `"cancelled"` and `"net"` (a `net.NetError`),
 * which pass through untouched. The backend client stays in its field of
 * the `Store` for everything else.
 *
 * @module cloudstorage
 * @example
 *   def cfg as cloudstorage.Config;
 *   $cfg.backend = "webdav";
 *   $cfg.url = "https://cloud.example.com/remote.php/dav/files/alice";
 *   $cfg.user = "alice";
 *   $cfg.secret = $appPassword;
 *   def s as cloudstorage.Store init cloudstorage.connect($cfg);
 *   cloudstorage.put($s, "/backups/db.sql", $data);
 */
use convert;
use encoding;
use fs;
use lists;
use maps;
use math;
use regex;
use strings;
use time;
use uuid;
import "@deckyard/koofr/" as koofr;
import "@deckyard/seafile/" as seafile;
import "@deckyard/onedrive/" as onedrive;
import "webdav.j" as webdav;
import "s3.j" as s3;
import "http.j" as http;

/** The `kind` of every error the deck throws. */
export def const ERROR_KIND as string init "cloudstorage";

/** The backends a `Store` can hold. */
export def const BACKENDS as list of string init ["koofr", "seafile", "onedrive", "webdav", "s3"];

/** The largest file `get` accepts with `maxBytes` 0 (64 MiB). */
export def const DOWNLOAD_LIMIT as int init 67108864;

/** The most listing pages (1000 keys each) one S3 folder listing reads before it refuses. */
export def const S3_MAX_PAGES as int init 1000;

# The kinds that pass through every verb as they are.
def const GENERIC_KINDS as list of string init ["limit", "timeout", "closed", "cancelled", "net"];

# What makes a path bad: an empty, `.` or `..` segment, a trailing `/`, or
# a control character.
def const BAD_PATH as string init '//|/\.{1,2}(/|$)|/$|[\x00-\x1f\x7f]';

# The name prefix of the folder a renamed Seafile copy is staged in.
def const STAGE_PREFIX as string init ".cloudstorage-";

# An XML entity or character reference.
def const ENTITY as string init '&(#[xX][0-9A-Fa-f]{1,6}|#[0-9]{1,7}|lt|gt|quot|apos|amp);';

# The layout of an HTTP date (`Last-Modified`).
def const HTTP_DATE as string init "%a, %d %b %Y %H:%M:%S GMT";

/**
 * A storage backend and its client. Build it with `connect` or one of the
 * `from*` functions; only the fields of its backend are set.
 *
 * @field backend {string} one of `BACKENDS`
 * @field root {string} the folder of the backend the store's `/` stands
 *   for; `/` for the backend's own root
 * @field koofr {koofr.Client} the Koofr client
 * @field mount {string} the Koofr mount id
 * @field seafile {seafile.Client} the Seafile client
 * @field library {string} the Seafile library id; "" for a library API
 *   token client
 * @field onedrive {onedrive.Client} the OneDrive client, its drive chosen
 * @field webdav {webdav.Client} the WebDAV client
 * @field s3 {s3.Client} the S3 client
 * @field bucket {string} the S3 bucket
 * @field skipS3NameCheck {bool} whether S3 writes skip the check that a name
 *   is not both a file and a folder, for a key pair that may only write
 */
export def struct Store {
    backend as string,
    root as string,
    koofr as koofr.Client,
    mount as string,
    seafile as seafile.Client,
    library as string,
    onedrive as onedrive.Client,
    webdav as webdav.Client,
    s3 as s3.Client,
    bucket as string,
    skipS3NameCheck as bool init false
};

/**
 * What `connect` builds a `Store` from, e.g. read from a configuration
 * file. A field the backend does not use must be "". Build it from the zero
 * value: `def cfg as cloudstorage.Config;` then set fields.
 *
 * @field backend {string} one of `BACKENDS`
 * @field url {string} the service's base URL; "" for Koofr's own service
 *   (`koofr.DEFAULT_URL`) and for Microsoft Graph; the endpoint for S3
 * @field user {string} Koofr e-mail (with an app password), Seafile login
 *   (with its password), WebDAV user, S3 access key id; "" to use `secret`
 *   as a token
 * @field secret {string} the password, app password, token or S3 secret
 *   key; "" for no credentials
 * @field space {string} Koofr mount id ("" for the primary mount), Seafile
 *   library id, OneDrive drive id ("" for the user's own drive), S3 bucket
 * @field region {string} the S3 signing region
 * @field tenant {string} the OneDrive tenant: `common`, `consumers`,
 *   `organizations`, a tenant id or a domain
 * @field clientId {string} the OneDrive application (client) id
 * @field tokenFile {string} the OneDrive token file (`oauth.save`'s format,
 *   from the onedrive deck's sign-in); refreshed tokens are saved back
 * @field root {string} the folder the store is rooted at; "" or `/` for the
 *   backend's root
 * @field skipS3NameCheck {bool} whether S3 writes skip the check that a name
 *   is not both a file and a folder, for a key pair that may only write
 */
export def struct Config {
    backend as string,
    url as string,
    user as string,
    secret as string,
    space as string,
    region as string,
    tenant as string,
    clientId as string,
    tokenFile as string,
    root as string,
    skipS3NameCheck as bool init false
};

/**
 * A failed request or a refused value. Every error of kind
 * `"cloudstorage"` is one, so its fields are safe to read once the kind
 * matches.
 *
 * @field kind {string} always `"cloudstorage"` (`ERROR_KIND`)
 * @field message {string} what failed, starting with who reported it: the
 *   backend (`koofr: `, `seafile: `, `onedrive: `, `webdav: `, `s3: `) or
 *   `cloudstorage: `
 * @field status {int} the HTTP status (404 a missing path, 409 a target
 *   that exists or a file in the way, 401, 403, ...); 0 when no answer was
 *   read and for a local check
 * @field backend {string} the backend of the `Store`; "" for a `Store`
 *   built without a constructor
 */
export def struct CloudstorageError {
    kind as string,
    message as string,
    status as int,
    backend as string
};

/**
 * A file or folder.
 *
 * @field path {string} the path in the store, e.g. `/docs/a.txt`; `/` for
 *   its root
 * @field name {string} the last segment; "" for the root
 * @field isDir {bool} whether it is a folder
 * @field size {int} bytes; 0 for a folder
 * @field modified {int} the last change, Unix seconds; 0 when not reported
 * @field etag {string} an opaque tag that changes with the content: Koofr's
 *   MD5 hash, Seafile's object id, OneDrive's `cTag`, the WebDAV or S3
 *   `ETag`; "" for a folder and when not reported. Comparable only within
 *   one backend
 */
export def struct Entry {
    path as string,
    name as string,
    isDir as bool,
    size as int,
    modified as int,
    etag as string
};

# An S3 object from a listing.
def struct S3Object {
    key as string,
    size as int,
    modified as int,
    etag as string
};

# --- errors -----------------------------------------------------------------

# fail throws the CloudstorageError of a check of the deck's own.
func fail(s as Store, status as int, message as string) {
    throw CloudstorageError{
        kind: ERROR_KIND,
        message: "cloudstorage: " + $message,
        status: $status,
        backend: $s.backend
    };
}

# passes says whether a caught error goes on as it is: a generic kind, or a
# CloudstorageError already.
func passes(kind as string) {
    return $kind == ERROR_KIND or lists.contains(GENERIC_KINDS, $kind);
}

# failFrom throws the CloudstorageError a backend's failure becomes. The
# message stays as the backend wrote it (`koofr: ...`); a failure of another
# kind (OneDrive's "oauth" or "fs", an interpreter error) gets the backend
# and its kind in front.
func failFrom(s as Store, kind as string, message as string, status as int) {
    def text as string init $message;
    if ($kind != $s.backend) {
        $text = $s.backend + ": " + $kind + ": " + $message;
    }
    throw CloudstorageError{kind: ERROR_KIND, message: $text, status: $status, backend: $s.backend};
}

# shown quotes a caller's string for a message: cut to 60 characters,
# anything but printable ASCII as `?`.
func shown(text as string) {
    def cut as string init $text;
    def more as string init "";
    if (len($text) > 60) {
        $cut = $text[..60];
        $more = "...";
    }
    return "\"" + regex.replace("[^ -~]", $cut, "?") + $more + "\"";
}

# notFound throws the 404 of a path the deck itself found missing.
func notFound(s as Store, at as string) {
    fail($s, 404, $s.backend + ": " + shown($at) + " does not exist");
}

# --- paths ------------------------------------------------------------------

# goodPath says whether a path is absolute with no empty, `.` or `..`
# segment, no trailing `/` but on the root, and no control character.
func goodPath(path as string) {
    if ($path == "/") {
        return true;
    }
    return strings.startsWith($path, "/") and not regex.matches(BAD_PATH, $path);
}

# checkPath refuses a path `goodPath` does not accept.
func checkPath(s as Store, path as string) {
    if (not goodPath($path)) {
        fail(
            $s,
            0,
            "a path starts with /, has no empty, . or .. segments, no trailing / and " +
                "no control characters, got " + shown($path));
    }
    return $path;
}

# parentOf is the folder a path other than `/` is in.
func parentOf(path as string) {
    def at as int init strings.lastIndexOf($path, "/");
    if ($at <= 0) {
        return "/";
    }
    return $path[..$at];
}

# nameOf is the last segment of a path; "" for `/`.
func nameOf(path as string) {
    return $path[strings.lastIndexOf($path, "/") + 1..];
}

# joinPath is a name below a folder.
func joinPath(dir as string, name as string) {
    if ($dir == "/") {
        return "/" + $name;
    }
    return $dir + "/" + $name;
}

# childPath is a listed name below a folder. A name that is no path segment
# (empty, `.`, `..`, with a `/`) would lead out of the folder.
func childPath(s as Store, dir as string, name as string) {
    if ($name == "" or strings.contains($name, "/") or not goodPath("/" + $name)) {
        fail(
            $s,
            0,
            $s.backend + ": the listing has the name " + shown($name) + ", not a file name");
    }
    return joinPath($dir, $name);
}

# isBelow says whether `path` lies inside the folder `dir`.
func isBelow(path as string, dir as string) {
    return $dir == "/" or strings.startsWith($path, $dir + "/");
}

# checkStore refuses a Store no constructor built.
func checkStore(s as Store) {
    if (not lists.contains(BACKENDS, $s.backend) or $s.root == "") {
        fail(
            $s,
            0,
            "no backend " + shown($s.backend) + "; build the Store with connect or a from* " +
                "function");
    }
}

# located checks the store and a caller's path and returns the path in the
# backend, the store's root in front.
func located(s as Store, path as string) {
    checkStore($s);
    checkPath($s, $path);
    if ($s.root == "/") {
        return $path;
    }
    if ($path == "/") {
        return $s.root;
    }
    return $s.root + $path;
}

# --- constructors -----------------------------------------------------------

/**
 * A store on Koofr.
 *
 * @param c {koofr.Client} the client, from `koofr.client` and its `with*`
 *   options
 * @param mountId {string} the mount, from `koofr.mounts` or
 *   `koofr.primaryMount`
 * @return {Store} the store
 * @throws {CloudstorageError} kind `"cloudstorage"` for an empty mount id
 * @example
 *   def c as koofr.Client init koofr.client(koofr.DEFAULT_URL);
 *   $c = koofr.withAppPassword($c, $email, $password);
 *   def s as cloudstorage.Store init cloudstorage.fromKoofr($c, koofr.primaryMount($c).id);
 */
export func fromKoofr(c as koofr.Client, mountId as string) as Store {
    def s as Store;
    $s.backend = "koofr";
    $s.root = "/";
    if ($mountId == "") {
        fail($s, 0, "a Koofr store needs a mount id");
    }
    $s.koofr = $c;
    $s.mount = $mountId;
    return $s;
}

/**
 * A store on one Seafile library.
 *
 * @param c {seafile.Client} the client, from `seafile.client` with
 *   `seafile.withToken` or `seafile.withRepoToken`
 * @param libraryId {string} the library; "" only for a library API token
 *   client, which knows its own
 * @return {Store} the store
 * @throws {CloudstorageError} kind `"cloudstorage"` for an empty library id
 *   with an account token
 * @example
 *   def c as seafile.Client init seafile.client("https://seafile.example.com");
 *   $c = seafile.withToken($c, $token);
 *   def s as cloudstorage.Store init cloudstorage.fromSeafile($c, $libraryId);
 */
export func fromSeafile(c as seafile.Client, libraryId as string) as Store {
    def s as Store;
    $s.backend = "seafile";
    $s.root = "/";
    if ($libraryId == "" and not $c.repoToken) {
        fail($s, 0, "a Seafile store with an account token needs a library id");
    }
    $s.seafile = $c;
    $s.library = $libraryId;
    return $s;
}

/**
 * A store on a OneDrive or SharePoint drive.
 *
 * @param c {onedrive.Client} the client, from `onedrive.client`,
 *   `onedrive.fromTokenFile` or `onedrive.appClient`, its drive chosen
 * @return {Store} the store
 * @example
 *   def cfg as oauth.Config init onedrive.config("consumers", $clientId, "");
 *   def c as onedrive.Client init onedrive.fromTokenFile($cfg, "onedrive.json");
 *   def s as cloudstorage.Store init cloudstorage.fromOnedrive($c);
 */
export func fromOnedrive(c as onedrive.Client) as Store {
    def s as Store;
    $s.backend = "onedrive";
    $s.root = "/";
    $s.onedrive = $c;
    return $s;
}

/**
 * A store on a WebDAV server (Nextcloud, ownCloud, Apache, a NAS, ...).
 *
 * @param c {webdav.Client} the client, from `webdav.connect` and its
 *   `with*` options
 * @return {Store} the store
 * @example
 *   def c as webdav.Client init webdav.connect("https://dav.example.com/files/alice");
 *   $c = webdav.withBasicAuth($c, "alice", $appPassword);
 *   def s as cloudstorage.Store init cloudstorage.fromWebdav($c);
 */
export func fromWebdav(c as webdav.Client) as Store {
    def s as Store;
    $s.backend = "webdav";
    $s.root = "/";
    $s.webdav = $c;
    return $s;
}

/**
 * A store on one S3 bucket (AWS, MinIO, Cloudflare R2, Backblaze B2, ...).
 *
 * @param c {s3.Client} the client, from `s3.connect`
 * @param bucket {string} the bucket
 * @return {Store} the store
 * @throws {CloudstorageError} kind `"cloudstorage"` for an empty bucket
 * @example
 *   def url as string init "https://s3.eu-central-1.amazonaws.com";
 *   def c as s3.Client init s3.connect($url, "eu-central-1", $key, $secret);
 *   def s as cloudstorage.Store init cloudstorage.fromS3($c, "backups");
 */
export func fromS3(c as s3.Client, bucket as string) as Store {
    def s as Store;
    $s.backend = "s3";
    $s.root = "/";
    if ($bucket == "") {
        fail($s, 0, "an S3 store needs a bucket");
    }
    $s.s3 = $c;
    $s.bucket = $bucket;
    return $s;
}

/**
 * The same store rooted at a folder: the store's `/` is that folder, and
 * entry paths are relative to it. The folder is neither checked nor made.
 *
 * @param s {Store} the store
 * @param path {string} a folder in the store, `/` for no change
 * @return {Store} the store, rooted there
 * @throws {CloudstorageError} kind `"cloudstorage"` for a bad path or a
 *   store without a backend
 * @example
 *   def backups as cloudstorage.Store init cloudstorage.withRoot($s, "/backups/db");
 */
export func withRoot(s as Store, path as string) as Store {
    def out as Store init $s;
    $out.root = located($s, $path);
    return $out;
}

# connectCheck refuses a Config field the backend does not use.
func connectCheck(s as Store, cfg as Config, unused as list of string) {
    def values as map of string to string init {
        "url": $cfg.url,
        "user": $cfg.user,
        "secret": $cfg.secret,
        "space": $cfg.space,
        "region": $cfg.region,
        "tenant": $cfg.tenant,
        "clientId": $cfg.clientId,
        "tokenFile": $cfg.tokenFile
    };
    if ($cfg.skipS3NameCheck and $s.backend != "s3") {
        fail($s, 0, "Config.skipS3NameCheck is not used by " + $s.backend + "; leave it false");
    }
    for (def name in $unused) {
        if ($values[$name] != "") {
            fail($s, 0, "Config." + $name + " is not used by " + $s.backend + "; leave it \"\"");
        }
    }
}

# connectRequire refuses an empty Config field the backend needs.
func connectRequire(s as Store, name as string, value as string) {
    if ($value == "") {
        fail($s, 0, $s.backend + " needs Config." + $name);
    }
}

# connectOn builds the store of a known backend name.
func connectOn(s as Store, cfg as Config) {
    match ($cfg.backend) {
        when "koofr" {
            connectCheck($s, $cfg, ["region", "tenant", "clientId", "tokenFile"]);
            def url as string init $cfg.url;
            if ($url == "") {
                $url = koofr.DEFAULT_URL;
            }
            def c as koofr.Client init koofr.client($url);
            if ($cfg.user != "") {
                $c = koofr.withAppPassword($c, $cfg.user, $cfg.secret);
            } elseif ($cfg.secret != "") {
                $c = koofr.withToken($c, $cfg.secret);
            }
            def mount as string init $cfg.space;
            if ($mount == "") {
                $mount = koofr.primaryMount($c).id;
            }
            return fromKoofr($c, $mount);
        }
        when "seafile" {
            connectCheck($s, $cfg, ["region", "tenant", "clientId", "tokenFile"]);
            connectRequire($s, "url", $cfg.url);
            connectRequire($s, "space", $cfg.space);
            def c as seafile.Client init seafile.client($cfg.url);
            if ($cfg.user != "") {
                $c = seafile.withToken($c, seafile.login($c, $cfg.user, $cfg.secret, ""));
            } elseif ($cfg.secret != "") {
                $c = seafile.withToken($c, $cfg.secret);
            }
            return fromSeafile($c, $cfg.space);
        }
        when "onedrive" {
            connectCheck($s, $cfg, ["user", "secret", "region"]);
            connectRequire($s, "tenant", $cfg.tenant);
            connectRequire($s, "clientId", $cfg.clientId);
            connectRequire($s, "tokenFile", $cfg.tokenFile);
            def c as onedrive.Client init onedrive.fromTokenFile(
                onedrive.config($cfg.tenant, $cfg.clientId, ""),
                $cfg.tokenFile);
            if ($cfg.url != "") {
                $c = onedrive.withGraphUrl($c, $cfg.url);
            }
            if ($cfg.space != "") {
                $c = onedrive.withDrive($c, $cfg.space);
            }
            return fromOnedrive($c);
        }
        when "webdav" {
            connectCheck($s, $cfg, ["space", "region", "tenant", "clientId", "tokenFile"]);
            connectRequire($s, "url", $cfg.url);
            def c as webdav.Client init webdav.connect($cfg.url);
            if ($cfg.user != "") {
                $c = webdav.withBasicAuth($c, $cfg.user, $cfg.secret);
            } elseif ($cfg.secret != "") {
                $c = webdav.withToken($c, $cfg.secret);
            }
            return fromWebdav($c);
        }
    }
    connectCheck($s, $cfg, ["tenant", "clientId", "tokenFile"]);
    connectRequire($s, "url", $cfg.url);
    connectRequire($s, "region", $cfg.region);
    connectRequire($s, "space", $cfg.space);
    def out as Store init fromS3(
        s3.connect($cfg.url, $cfg.region, $cfg.user, $cfg.secret),
        $cfg.space);
    $out.skipS3NameCheck = $cfg.skipS3NameCheck;
    return $out;
}

/**
 * A store by name, with the backend's client built here, so a program needs
 * no import of the backend and can take it from a configuration file. Koofr
 * with no `space` asks for the primary mount and Seafile with a `user` logs
 * in (one request each); nothing else is sent. For a CA certificate,
 * timeouts, retries or plain http, build the client with the backend and use
 * a `from*` function.
 *
 * @param cfg {Config} the backend, address, credentials and space
 * @return {Store} the store
 * @throws {CloudstorageError} kind `"cloudstorage"` for an unknown backend,
 *   a missing or unused field, a value the backend refuses, or a failed
 *   login or mount lookup
 * @example
 *   def cfg as cloudstorage.Config;
 *   $cfg.backend = "s3";
 *   $cfg.url = "https://s3.eu-central-1.amazonaws.com";
 *   $cfg.region = "eu-central-1";
 *   $cfg.user = $accessKey;
 *   $cfg.secret = $secretKey;
 *   $cfg.space = "backups";
 *   def s as cloudstorage.Store init cloudstorage.connect($cfg);
 */
export func connect(cfg as Config) as Store {
    def s as Store;
    $s.backend = $cfg.backend;
    if (not lists.contains(BACKENDS, $cfg.backend)) {
        $s.backend = "";
        fail(
            $s,
            0,
            "a backend is one of " + strings.join(BACKENDS, ", ") + ", got " +
                shown($cfg.backend));
    }
    def out as Store;
    try {
        $out = connectOn($s, $cfg);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    if ($cfg.root == "") {
        return $out;
    }
    return withRoot($out, $cfg.root);
}

# --- entries ----------------------------------------------------------------

# entryOf builds an Entry; a folder has no size or tag.
func entryOf(path as string, isDir as bool, size as int, modified as int, etag as string) {
    if ($isDir) {
        return Entry{
            path: $path,
            name: nameOf($path),
            isDir: true,
            size: 0,
            modified: $modified,
            etag: ""
        };
    }
    return Entry{
        path: $path,
        name: nameOf($path),
        isDir: false,
        size: $size,
        modified: $modified,
        etag: $etag
    };
}

# isoSeconds is an ISO 8601 time as Unix seconds; "" is 0.
func isoSeconds(s as Store, stamp as string) {
    if ($stamp == "") {
        return 0;
    }
    def t as int init 0;
    try {
        $t = time.unix(time.fromIso($stamp));
    } catch (e) {
        fail($s, 0, $s.backend + ": the time " + shown($stamp) + " is not ISO 8601");
    }
    return $t;
}

# rootEntry is the entry of the store's root.
func rootEntry() {
    return entryOf("/", true, 0, 0, "");
}

# sortedEntries orders entries by name.
func sortedEntries(byName as map of string to Entry) {
    def out as list of Entry init [];
    for (def name in lists.sort(maps.keys($byName))) {
        $out[] = $byName[$name];
    }
    return $out;
}

# --- S3 ---------------------------------------------------------------------

# s3Key is the object key of a backend path.
func s3Key(p as string) {
    return $p[1..];
}

# s3Prefix is the key prefix of the objects inside a backend folder.
func s3Prefix(p as string) {
    if ($p == "/") {
        return "";
    }
    return $p[1..] + "/";
}

# s3Ok throws the S3Error of a reply that is not 2xx.
func s3Ok(r as http.Response) {
    if ($r.status < 200 or $r.status > 299) {
        def e as s3.S3Error init s3.errorOf($r);
        throw $e;
    }
    return $r;
}

# s3Header is a header of a reply, "" when absent.
func s3Header(r as http.Response, name as string) {
    if (maps.has($r.headers, $name)) {
        return $r.headers[$name];
    }
    return "";
}

# s3Head is the HEAD reply of an object: 200, or 404 when there is none;
# any other status throws.
func s3Head(s as Store, p as string) {
    def r as http.Response init s3.head($s.s3, $s.bucket, s3Key($p));
    if ($r.status == 404) {
        return $r;
    }
    return s3Ok($r);
}

# s3Number reads a byte count from a reply.
func s3Number(s as Store, text as string, what as string) {
    if (not regex.matches('^[0-9]{1,18}$', $text)) {
        fail($s, 0, "s3: " + $what + " " + shown($text) + " is not a byte count");
    }
    return convert.toInt($text);
}

# s3FileEntry is the entry of an object from its HEAD reply.
func s3FileEntry(s as Store, at as string, r as http.Response) {
    def modified as int init 0;
    def stamp as string init s3Header($r, "last-modified");
    if ($stamp != "") {
        try {
            $modified = time.unix(time.parse($stamp, HTTP_DATE));
        } catch (e) {
            fail($s, 0, "s3: Last-Modified " + shown($stamp) + " is not an HTTP date");
        }
    }
    return entryOf(
        $at,
        false,
        s3Number($s, s3Header($r, "content-length"), "Content-Length"),
        $modified,
        s3Header($r, "etag"));
}

# xmlText decodes the predefined XML entities and the numeric references in
# a listing field.
func xmlText(text as string) {
    if (not strings.contains($text, "&")) {
        return $text;
    }
    def out as list of string init [];
    def pos as int init 0;
    for (def m in regex.findAll(ENTITY, $text)) {
        $out[] = $text[$pos..$m.start];
        def name as string init $m.groups[0];
        match ($name) {
            when "lt" { $out[] = "<"; }
            when "gt" { $out[] = ">"; }
            when "quot" { $out[] = "\""; }
            when "apos" { $out[] = "'"; }
            when "amp" { $out[] = "&"; }
            else {
                def code as int init 0;
                if (strings.startsWith($name, "#x") or strings.startsWith($name, "#X")) {
                    $code = convert.toInt($name[2..], 16);
                } else {
                    $code = convert.toInt($name[1..]);
                }
                $out[] = convert.fromCodepoint($code);
            }
        }
        $pos = $m.end;
    }
    $out[] = $text[$pos..];
    return strings.join($out, "");
}

# s3Field is the text of the `<name>` element of a listing entry.
func s3Field(s as Store, block as string, name as string) {
    def m as regex.Match init regex.find("<" + $name + ">([^<]*)</" + $name + ">", $block);
    if ($m.start < 0) {
        fail($s, 0, "s3: a listing entry has no " + $name);
    }
    return xmlText($m.groups[0]);
}

# s3Page reads the objects of one ListObjectsV2 page whose key starts with
# `prefix`; the other fields are read for those only.
func s3Page(s as Store, body as string, prefix as string) {
    def out as list of S3Object init [];
    def blocks as list of regex.Match init regex.findAll('(?s)<Contents>(.*?)</Contents>', $body);
    if (len($blocks) != len(s3.objectKeys($body))) {
        fail($s, 0, "s3: the listing has keys outside <Contents>");
    }
    for (def m in $blocks) {
        def block as string init $m.groups[0];
        def key as string init s3Field($s, $block, "Key");
        if (not strings.startsWith($key, $prefix)) {
            continue;
        }
        $out[] = S3Object{
            key: $key,
            size: s3Number($s, s3Field($s, $block, "Size"), "Size"),
            modified: isoSeconds($s, s3Field($s, $block, "LastModified")),
            etag: s3Field($s, $block, "ETag")
        };
    }
    return $out;
}

# s3Objects lists every object whose key starts with `prefix`: the server
# lists only those (`ListOptions.prefix`), at most S3_MAX_PAGES pages, and
# each page is filtered again in case a server ignores the prefix.
func s3Objects(s as Store, prefix as string) {
    def out as list of S3Object init [];
    def o as s3.ListOptions;
    $o.prefix = $prefix;
    def r as http.Response init s3Ok(s3.listObjects($s.s3, $s.bucket, $o));
    def pages as int init 1;
    while (true) {
        for (def object in s3Page($s, $r.body, $prefix)) {
            $out[] = $object;
        }
        if (not s3.isTruncated($r.body)) {
            break;
        }
        def token as string init s3.nextContinuationToken($r.body);
        if ($token == "") {
            fail($s, 0, "s3: a truncated listing has no continuation token");
        }
        if ($pages >= S3_MAX_PAGES) {
            throw Error{
                kind: "limit",
                message: "cloudstorage: s3: the listing of " + shown($prefix) +
                    " has more than " + convert.toString(S3_MAX_PAGES) + " pages"
            };
        }
        $o.continuationToken = $token;
        $r = s3Ok(s3.listObjects($s.s3, $s.bucket, $o));
        $pages = $pages + 1;
    }
    return $out;
}

# s3IsDir says whether any object lies inside a backend folder.
func s3IsDir(s as Store, p as string) {
    return $p == "/" or len(s3Objects($s, s3Prefix($p))) > 0;
}

# s3Taken throws the 409 of a write that would leave a name both a file and
# a folder, which no listing of its parent could show.
func s3Taken(s as Store, p as string, what as string) {
    fail($s, 409, "s3: " + shown($p) + " is a " + $what);
}

# s3FreeParents checks that no folder above a backend path is an object, one
# HEAD each. A store with skipS3NameCheck asks nothing.
func s3FreeParents(s as Store, p as string) {
    if ($s.skipS3NameCheck) {
        return;
    }
    def dir as string init parentOf($p);
    while ($dir != "/") {
        if (s3Head($s, $dir).status == 200) {
            s3Taken($s, $dir, "file");
        }
        $dir = parentOf($dir);
    }
}

# s3Put writes an object unless a folder has its name or a file is one of
# its parents. The first page of the folder's keys answers whether it exists.
func s3Put(s as Store, p as string, data as bytes) {
    if (not $s.skipS3NameCheck) {
        s3FreeParents($s, $p);
        def prefix as string init s3Prefix($p);
        def page as http.Response init s3Ok(
            s3.listObjects($s.s3, $s.bucket, s3.ListOptions{prefix: $prefix}));
        if (len(s3Page($s, $page.body, $prefix)) > 0) {
            s3Taken($s, $p, "folder");
        }
    }
    s3Ok(s3.putBytes($s.s3, $s.bucket, s3Key($p), $data));
}

# s3Exists: an object, or a folder with something in it.
func s3Exists(s as Store, p as string) {
    if ($p == "/") {
        return true;
    }
    if (s3Head($s, $p).status == 200) {
        return true;
    }
    return s3IsDir($s, $p);
}

# s3Stat is the entry of an object, or of a folder with something in it.
func s3Stat(s as Store, p as string, at as string) {
    def r as http.Response init s3Head($s, $p);
    if ($r.status == 200) {
        return s3FileEntry($s, $at, $r);
    }
    if (not s3IsDir($s, $p)) {
        notFound($s, $at);
    }
    return entryOf($at, true, 0, 0, "");
}

# s3List lists a folder: the objects right below it, and a folder for each
# first segment of a longer key. A folder marker (a key ending in `/`) is
# not listed itself.
func s3List(s as Store, p as string, at as string) {
    def prefix as string init s3Prefix($p);
    def objects as list of S3Object init s3Objects($s, $prefix);
    if (len($objects) == 0 and $p != "/") {
        notFound($s, $at);
    }
    def byName as map of string to Entry init {};
    for (def o in $objects) {
        def rest as string init $o.key[len($prefix)..];
        if ($rest == "") {
            continue;
        }
        def slash as int init strings.indexOf($rest, "/");
        def name as string init $rest;
        def isDir as bool init false;
        if ($slash >= 0) {
            $name = $rest[..$slash];
            $isDir = true;
        }
        if ($name == "" or not goodPath("/" + $name)) {
            fail($s, 0, "s3: the key " + shown($o.key) + " is not a path this deck can list");
        }
        if (maps.has($byName, $name)) {
            if ($byName[$name].isDir != $isDir) {
                fail(
                    $s,
                    0,
                    "s3: " + shown(joinPath($at, $name)) + " is both an object and a folder");
            }
            continue;
        }
        if ($isDir) {
            $byName[$name] = entryOf(joinPath($at, $name), true, 0, 0, "");
        } else {
            $byName[$name] = entryOf(joinPath($at, $name), false, $o.size, $o.modified, $o.etag);
        }
    }
    return sortedEntries($byName);
}

# overCap throws the "limit" of an object larger than `get` accepts.
func overCap(at as string, size as int, cap as int) {
    throw Error{
        kind: "limit",
        message: "cloudstorage: s3: GET " + shown($at) + ": the object is " +
            convert.toString($size) + " bytes, over the limit of " + convert.toString($cap)
    };
}

# s3Get downloads an object, its size checked against the cap before the
# download (HEAD) and by the download itself, which stops at the cap.
func s3Get(s as Store, p as string, at as string, cap as int) {
    def head as http.Response init s3Head($s, $p);
    if ($head.status == 404) {
        def missing as s3.S3Error init s3.errorOf($head);
        throw $missing;
    }
    def size as int init s3Number($s, s3Header($head, "content-length"), "Content-Length");
    if ($size > $cap) {
        overCap($at, $size, $cap);
    }
    # the caller's cap, not the s3 module's 64 MiB default
    def r as http.BytesResponse init s3.getBytes(
        $s.s3,
        $s.bucket,
        s3Key($p),
        s3.GetOptions{maxBytes: $cap});
    if ($r.status != 200) {
        def text as string init "";
        try {
            $text = encoding.decode("utf-8", $r.body);
        } catch (e) {
            $text = "";
        }
        def failed as s3.S3Error init s3.errorOf(http.Response{
            status: $r.status,
            statusText: $r.statusText,
            headers: $r.headers,
            body: $text
        });
        throw $failed;
    }
    return $r.body;
}

# s3Delete deletes one object.
func s3Delete(s as Store, key as string) {
    s3Ok(s3.delete($s.s3, $s.bucket, $key));
}

# s3Remove deletes an object, or every object inside a folder.
func s3Remove(s as Store, p as string, at as string) {
    if (s3Head($s, $p).status == 200) {
        s3Delete($s, s3Key($p));
        return;
    }
    def objects as list of S3Object init s3Objects($s, s3Prefix($p));
    if (len($objects) == 0) {
        notFound($s, $at);
    }
    for (def o in $objects) {
        s3Delete($s, $o.key);
    }
}

# s3Relocate copies an object, or every object inside a folder, to the
# target; a move then deletes the sources once every copy is made.
func s3Relocate(s as Store, op as string, a as string, b as string, at as string) {
    def sources as list of string init [];
    def targets as list of string init [];
    if (s3Head($s, $a).status == 200) {
        $sources[] = s3Key($a);
        $targets[] = s3Key($b);
    } else {
        def prefix as string init s3Prefix($a);
        for (def o in s3Objects($s, $prefix)) {
            $sources[] = $o.key;
            $targets[] = s3Prefix($b) + $o.key[len($prefix)..];
        }
        if (len($sources) == 0) {
            notFound($s, $at);
        }
    }
    for (def i in 0..len($sources)) {
        s3Ok(s3.copy($s.s3, $s.bucket, $sources[$i], $s.bucket, $targets[$i]));
    }
    if ($op == "move") {
        for (def key in $sources) {
            s3Delete($s, $key);
        }
    }
}

# --- Seafile ----------------------------------------------------------------

# seafileStat is a file's detail, or a folder's when there is no such file.
func seafileStat(s as Store, p as string, at as string) {
    def f as seafile.Entry;
    def missing as bool init false;
    try {
        $f = seafile.fileDetail($s.seafile, $s.library, $p);
    } catch (e) {
        if ($e.kind != seafile.ERROR_KIND) {
            throw $e;
        }
        if ($e.status != 404) {
            throw $e;
        }
        $missing = true;
    }
    if (not $missing) {
        return entryOf($at, false, $f.size, $f.mtime, $f.id);
    }
    if ($s.seafile.repoToken) {
        # dir/detail needs an account token: find the folder in its parent
        for (def d in seafile.listDir($s.seafile, $s.library, parentOf($p), "dir", false)) {
            if ($d.name == nameOf($p)) {
                return entryOf($at, true, 0, $d.mtime, "");
            }
        }
        notFound($s, $at);
    }
    def d as seafile.Entry init seafile.dirDetail($s.seafile, $s.library, $p);
    return entryOf($at, true, 0, $d.mtime, "");
}

# seafileRenamed checks that a Seafile rename gave the name asked for (it
# picks a free one when the name is taken).
func seafileRenamed(s as Store, got as string, want as string) {
    if ($got != $want) {
        fail($s, 409, "seafile: " + shown($want) + " is taken; Seafile stored " + shown($got));
    }
}

# dropStage removes a staging folder, best effort.
func dropStage(s as Store, stage as string) {
    try {
        seafile.remove($s.seafile, $s.library, $stage);
    } catch (e) {
        # at worst an empty hidden folder is left; the copy's outcome counts
        return;
    }
}

# seafileRelocate moves or copies with Seafile's verbs, which only move
# into a folder and keep the name (or pick a free one): a rename goes
# before or after the move, and a renamed copy is staged in a fresh folder.
func seafileRelocate(s as Store, op as string, a as string, b as string) {
    def c as seafile.Client init $s.seafile;
    def lib as string init $s.library;
    def fromDir as string init parentOf($a);
    def name as string init nameOf($a);
    def toDir as string init parentOf($b);
    def toName as string init nameOf($b);
    if ($name == $toName) {
        if ($op == "move") {
            seafile.move($c, $lib, $a, $lib, $toDir);
        } else {
            seafile.copy($c, $lib, $a, $lib, $toDir);
        }
        return;
    }
    if ($op == "move" and $fromDir == $toDir) {
        seafileRenamed($s, seafile.rename($c, $lib, $a, $toName), $b);
        return;
    }
    if ($op == "move") {
        def renamed as string init joinPath($fromDir, $toName);
        if (not seafile.exists($c, $lib, $renamed)) {
            seafileRenamed($s, seafile.rename($c, $lib, $a, $toName), $renamed);
            seafile.move($c, $lib, $renamed, $lib, $toDir);
            return;
        }
        def moved as string init joinPath($toDir, $name);
        if (not seafile.exists($c, $lib, $moved)) {
            seafile.move($c, $lib, $a, $lib, $toDir);
            seafileRenamed($s, seafile.rename($c, $lib, $moved, $toName), $b);
            return;
        }
        fail(
            $s,
            409,
            "seafile: a move keeps the name, and both " + shown($renamed) + " and " +
                shown($moved) + " are taken");
    }
    def stage as string init seafile.mkdir(
        $c,
        $lib,
        joinPath($toDir, STAGE_PREFIX + uuid.v4()),
        false);
    defer dropStage($s, $stage);
    seafile.copy($c, $lib, $a, $lib, $stage);
    def staged as string init joinPath($stage, $toName);
    seafileRenamed($s, seafile.rename($c, $lib, joinPath($stage, $name), $toName), $staged);
    seafile.move($c, $lib, $staged, $lib, $toDir);
}

# --- OneDrive ---------------------------------------------------------------

# onedriveGet downloads into memory; `cap` is resolved (MAX_INT: none).
func onedriveGet(s as Store, p as string, cap as int) {
    def o as onedrive.DownloadOptions;
    $o.maxBytes = $cap;
    return onedrive.downloadBytesWith($s.onedrive, $p, $o);
}

# onedrivePut uploads in one PUT up to the simple upload limit, otherwise
# from a private temporary file through an upload session.
func onedrivePut(s as Store, p as string, data as bytes) {
    def o as onedrive.UploadOptions;
    $o.conflict = "replace";
    if (len($data) <= onedrive.SIMPLE_UPLOAD_LIMIT) {
        return onedrive.putBytesWith($s.onedrive, $data, $p, $o);
    }
    def dir as string init fs.makeTempDir("", "cloudstorage-");
    defer fs.removeAll($dir);
    def file as string init $dir + "/content";
    fs.writeBytes($file, $data);
    return onedrive.uploadWith($s.onedrive, $file, $p, $o);
}

# --- WebDAV -----------------------------------------------------------------

# webdavPut writes a file; a 409 (a missing parent, RFC 4918) makes the
# parents and writes once more.
func webdavPut(s as Store, p as string, data as bytes) {
    try {
        webdav.put($s.webdav, $p, $data);
        return;
    } catch (e) {
        if ($e.kind != webdav.ERROR_KIND) {
            throw $e;
        }
        if ($e.status != 409) {
            throw $e;
        }
    }
    webdav.mkdirAll($s.webdav, parentOf($p));
    webdav.put($s.webdav, $p, $data);
}

# --- dispatch ---------------------------------------------------------------

# statAt is `stat` on a checked backend path.
func statAt(s as Store, p as string, at as string) {
    if ($p == "/") {
        return rootEntry();
    }
    match ($s.backend) {
        when "koofr" {
            def f as koofr.File init koofr.info($s.koofr, $s.mount, $p);
            return entryOf($at, $f.type == "dir", $f.size, $f.modified // 1000, $f.hash);
        }
        when "seafile" { return seafileStat($s, $p, $at); }
        when "onedrive" {
            def i as onedrive.Item init onedrive.item($s.onedrive, $p);
            return entryOf($at, $i.isFolder, $i.size, isoSeconds($s, $i.modified), $i.cTag);
        }
        when "webdav" {
            def r as webdav.Resource init webdav.stat($s.webdav, $p);
            return entryOf($at, $r.isDir, $r.size, $r.modified, $r.etag);
        }
    }
    return s3Stat($s, $p, $at);
}

# existsAt is `exists` on a checked backend path.
func existsAt(s as Store, p as string) {
    match ($s.backend) {
        when "koofr" { return koofr.exists($s.koofr, $s.mount, $p); }
        when "seafile" { return seafile.exists($s.seafile, $s.library, $p); }
        when "onedrive" { return onedrive.exists($s.onedrive, $p); }
        when "webdav" { return webdav.exists($s.webdav, $p); }
    }
    return s3Exists($s, $p);
}

# listAt is `list` on a checked backend path.
func listAt(s as Store, p as string, at as string) {
    def byName as map of string to Entry init {};
    match ($s.backend) {
        when "koofr" {
            for (def f in koofr.listFolder($s.koofr, $s.mount, $p)) {
                $byName[$f.name] = entryOf(
                    childPath($s, $at, $f.name),
                    $f.type == "dir",
                    $f.size,
                    $f.modified // 1000,
                    $f.hash);
            }
        }
        when "seafile" {
            for (def e in seafile.listDir($s.seafile, $s.library, $p, "", false)) {
                $byName[$e.name] = entryOf(
                    childPath($s, $at, $e.name),
                    $e.type == "dir",
                    $e.size,
                    $e.mtime,
                    $e.id);
            }
        }
        when "onedrive" {
            for (def i in onedrive.children($s.onedrive, $p)) {
                $byName[$i.name] = entryOf(
                    childPath($s, $at, $i.name),
                    $i.isFolder,
                    $i.size,
                    isoSeconds($s, $i.modified),
                    $i.cTag);
            }
        }
        when "webdav" {
            for (def r in webdav.readDir($s.webdav, $p)) {
                $byName[$r.name] = entryOf(
                    childPath($s, $at, $r.name),
                    $r.isDir,
                    $r.size,
                    $r.modified,
                    $r.etag);
            }
        }
        else { return s3List($s, $p, $at); }
    }
    return sortedEntries($byName);
}

# getAt is `get` on a checked backend path, `cap` resolved (MAX_INT: none).
func getAt(s as Store, p as string, at as string, cap as int) {
    def unbounded as int init $cap;
    if ($cap == math.MAX_INT) {
        $unbounded = -1;
    }
    match ($s.backend) {
        when "koofr" { return koofr.get($s.koofr, $s.mount, $p, $unbounded); }
        when "seafile" { return seafile.get($s.seafile, $s.library, $p, $unbounded); }
        when "onedrive" { return onedriveGet($s, $p, $cap); }
        when "webdav" { return webdav.get($s.webdav, $p, webdav.GetOptions{maxBytes: $cap}); }
    }
    return s3Get($s, $p, $at, $cap);
}

# mkdirAllAt is `mkdirAll` on a checked backend path. On S3 a folder is a
# zero-byte marker object whose key ends in `/`.
func mkdirAllAt(s as Store, p as string, at as string) {
    if ($p == "/") {
        return;
    }
    match ($s.backend) {
        when "koofr" { koofr.mkdirAll($s.koofr, $s.mount, $p); }
        when "seafile" { seafile.mkdir($s.seafile, $s.library, $p, true); }
        when "onedrive" { onedrive.mkdirAll($s.onedrive, $p); }
        when "webdav" { webdav.mkdirAll($s.webdav, $p); }
        else {
            if (not $s.skipS3NameCheck and s3Head($s, $p).status == 200) {
                s3Taken($s, $at, "file");
            }
            s3FreeParents($s, $p);
            def none as bytes;
            s3Ok(s3.putBytes($s.s3, $s.bucket, s3Prefix($p), $none));
        }
    }
}

# stored checks that a backend stored a file under the name asked for.
# OneDrive ignores case and keeps the name of the file it replaces.
func stored(s as Store, got as string, want as string) {
    if ($s.backend == "onedrive" and strings.lower($got) == strings.lower($want)) {
        return;
    }
    if ($got != $want) {
        fail($s, 409, $s.backend + ": " + shown($want) + " was stored as " + shown($got));
    }
}

# putAt is `put` on a checked backend path.
func putAt(s as Store, p as string, data as bytes) {
    match ($s.backend) {
        when "koofr" {
            mkdirAllAt($s, parentOf($p), parentOf($p));
            def o as koofr.PutOptions;
            $o.overwrite = true;
            stored($s, koofr.put($s.koofr, $s.mount, $p, $data, $o).path, $p);
        }
        when "seafile" {
            mkdirAllAt($s, parentOf($p), parentOf($p));
            stored($s, seafile.put($s.seafile, $s.library, $p, $data, true).path, $p);
        }
        when "onedrive" { stored($s, joinPath(parentOf($p), onedrivePut($s, $p, $data).name), $p); }
        when "webdav" { webdavPut($s, $p, $data); }
        else { s3Put($s, $p, $data); }
    }
}

# removeAt is `remove` on a checked backend path.
func removeAt(s as Store, p as string, at as string) {
    match ($s.backend) {
        when "koofr" { koofr.remove($s.koofr, $s.mount, $p); }
        when "seafile" {
            # Seafile skips a missing name without an error
            if (not seafile.exists($s.seafile, $s.library, $p)) {
                notFound($s, $at);
            }
            seafile.remove($s.seafile, $s.library, $p);
        }
        when "onedrive" { onedrive.remove($s.onedrive, $p); }
        when "webdav" { webdav.delete($s.webdav, $p); }
        else { s3Remove($s, $p, $at); }
    }
}

# relocateAt is `move` or `copy` on checked backend paths: the source must
# exist and the target must not; the target's folder is made.
func relocateAt(s as Store, op as string, a as string, b as string, from as string, at as string) {
    if (not existsAt($s, $a)) {
        notFound($s, $from);
    }
    if (existsAt($s, $b)) {
        fail($s, 409, $s.backend + ": " + shown($at) + " exists");
    }
    if ($s.backend != "s3") {
        mkdirAllAt($s, parentOf($b), parentOf($at));
    } else {
        s3FreeParents($s, $b);
    }
    match ($s.backend) {
        when "koofr" {
            def name as string init "";
            if ($op == "move") {
                $name = koofr.move($s.koofr, $s.mount, $a, $s.mount, $b);
            } else {
                $name = koofr.copy($s.koofr, $s.mount, $a, $s.mount, $b);
            }
            stored($s, joinPath(parentOf($b), $name), $b);
        }
        when "seafile" { seafileRelocate($s, $op, $a, $b); }
        when "onedrive" {
            if ($op == "move") {
                onedrive.move($s.onedrive, $a, parentOf($b), nameOf($b));
            } else {
                onedrive.waitCopy(
                    $s.onedrive,
                    onedrive.copy($s.onedrive, $a, parentOf($b), nameOf($b)));
            }
        }
        when "webdav" {
            if ($op == "move") {
                webdav.move($s.webdav, $a, $b, false);
            } else {
                webdav.copy($s.webdav, $a, $b, false);
            }
        }
        else { s3Relocate($s, $op, $a, $b, $from); }
    }
}

# capOf resolves `get`'s maxBytes.
func capOf(s as Store, maxBytes as int) {
    if ($maxBytes < 0) {
        fail(
            $s,
            0,
            "maxBytes is 0 for DOWNLOAD_LIMIT, math.MAX_INT for none, or a positive cap, got " +
                convert.toString($maxBytes));
    }
    if ($maxBytes == 0) {
        return DOWNLOAD_LIMIT;
    }
    return $maxBytes;
}

# checkPair refuses a move or copy of the root, onto itself or into itself.
func checkPair(s as Store, source as string, target as string, op as string) {
    if ($source == "/" or $target == "/") {
        fail($s, 0, "the root cannot be a source or target of " + $op);
    }
    if ($source == $target or isBelow($target, $source)) {
        fail($s, 0, "cannot " + $op + " " + shown($source) + " onto or into itself");
    }
}

# --- verbs ------------------------------------------------------------------

/**
 * One file or folder. The store's root is a folder, answered without a
 * request.
 *
 * @param s {Store} the store
 * @param path {string} e.g. `/docs/a.txt`
 * @return {Entry} the entry
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when it does
 *   not exist
 * @example
 *   def e as cloudstorage.Entry init cloudstorage.stat($s, "/docs/a.txt");
 */
export func stat(s as Store, path as string) as Entry {
    def p as string init located($s, $path);
    try {
        return statAt($s, $p, $path);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return rootEntry();
}

/**
 * Whether a file or folder exists. On S3 a folder exists while an object
 * lies inside it.
 *
 * @param s {Store} the store
 * @param path {string} the path; `/` is always there
 * @return {bool} whether it exists
 * @throws {CloudstorageError} kind `"cloudstorage"` on a refusal other than
 *   "not found"
 */
export func exists(s as Store, path as string) as bool {
    def p as string init located($s, $path);
    try {
        return existsAt($s, $p);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return false;
}

/**
 * The entries of a folder, by name. On S3 the first segment of a longer key
 * is a folder entry, and the listing reads the whole bucket (see
 * `S3_MAX_PAGES`).
 *
 * @param s {Store} the store
 * @param path {string} the folder, `/` for the root
 * @return {list of Entry} the entries, sorted by name
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when the
 *   folder does not exist
 * @throws {Error} kind `"limit"` past a backend's listing cap
 * @example
 *   for (def e in cloudstorage.listDir($s, "/docs")) {
 *       io.printf("%s %d\n", $e.path, $e.size);
 *   }
 */
export func listDir(s as Store, path as string) as list of Entry {
    def p as string init located($s, $path);
    try {
        return listAt($s, $p, $path);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return [];
}

/**
 * Download a file into memory.
 *
 * @param s {Store} the store
 * @param path {string} the file
 * @param maxBytes {int} the largest file accepted; 0 for `DOWNLOAD_LIMIT`,
 *   `math.MAX_INT` for no limit
 * @return {bytes} the content
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when it does
 *   not exist; status 0 for a negative `maxBytes` or the root
 * @throws {Error} kind `"limit"` for a file over `maxBytes`
 * @example
 *   def data as bytes init cloudstorage.get($s, "/docs/a.txt", 0);
 */
export func get(s as Store, path as string, maxBytes as int) as bytes {
    def p as string init located($s, $path);
    def cap as int init capOf($s, $maxBytes);
    if ($path == "/") {
        fail($s, 0, "the root is a folder");
    }
    try {
        return getAt($s, $p, $path, $cap);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    def none as bytes;
    return $none;
}

/**
 * Upload a file, replacing one of that name and making missing folders on
 * the way.
 *
 * @param s {Store} the store
 * @param path {string} the file, e.g. `/docs/a.txt`
 * @param data {bytes} the content
 * @throws {CloudstorageError} kind `"cloudstorage"` on the root, a folder in
 *   the way or a file where a folder is needed (status 409 on S3), or a
 *   refusal
 * @example
 *   cloudstorage.put($s, "/docs/a.txt", encoding.encode("utf-8", "hello"));
 */
export func put(s as Store, path as string, data as bytes) as null {
    def p as string init located($s, $path);
    if ($path == "/") {
        fail($s, 0, "a file needs a name");
    }
    try {
        putAt($s, $p, $data);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return;
}

/**
 * Make a folder and every missing parent. A folder that exists is left as
 * it is. On S3 the folder is a zero-byte marker object, `<key>/`.
 *
 * @param s {Store} the store
 * @param path {string} the folder, e.g. `/backups/2026/12`
 * @throws {CloudstorageError} kind `"cloudstorage"` when a file is in the
 *   way, or on a refusal
 * @example
 *   cloudstorage.mkdirAll($s, "/backups/2026/12");
 */
export func mkdirAll(s as Store, path as string) as null {
    def p as string init located($s, $path);
    try {
        mkdirAllAt($s, $p, $path);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return;
}

/**
 * Delete a file, or a folder with everything in it. Koofr, Seafile and
 * OneDrive keep it in their trash or recycle bin; WebDAV and S3 delete it
 * for good.
 *
 * @param s {Store} the store
 * @param path {string} the file or folder; not `/`
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when it does
 *   not exist; on the root
 * @example
 *   cloudstorage.remove($s, "/tmp/old");
 */
export func remove(s as Store, path as string) as null {
    def p as string init located($s, $path);
    if ($path == "/") {
        fail($s, 0, "the root cannot be removed");
    }
    try {
        removeAt($s, $p, $path);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return;
}

/**
 * Move or rename a file or folder. The target is the full new path; it
 * must not exist, and its missing folders are made.
 *
 * @param s {Store} the store
 * @param source {string} the file or folder
 * @param target {string} its new path
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when
 *   `source` does not exist, 409 when `target` exists; on the root, or a target inside
 *   the source
 * @example
 *   cloudstorage.move($s, "/inbox/a.txt", "/archive/2026/a.txt");
 */
export func move(s as Store, source as string, target as string) as null {
    def a as string init located($s, $source);
    def b as string init located($s, $target);
    checkPair($s, $source, $target, "move");
    try {
        relocateAt($s, "move", $a, $b, $source, $target);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return;
}

/**
 * Copy a file or folder. The target is the full path of the copy; it must
 * not exist, and its missing folders are made. OneDrive copies in the
 * background; this waits for it.
 *
 * @param s {Store} the store
 * @param source {string} the file or folder
 * @param target {string} the copy's path
 * @throws {CloudstorageError} kind `"cloudstorage"`, status 404 when
 *   `source` does not exist, 409 when `target` exists; on the root, or a target inside
 *   the source
 * @example
 *   cloudstorage.copy($s, "/docs/a.txt", "/docs/a.bak");
 */
export func copy(s as Store, source as string, target as string) as null {
    def a as string init located($s, $source);
    def b as string init located($s, $target);
    checkPair($s, $source, $target, "copy");
    try {
        relocateAt($s, "copy", $a, $b, $source, $target);
    } catch (e) {
        if (passes($e.kind)) {
            throw $e;
        }
        def status as int init 0;
        try {
            $status = $e.status;
        } catch (none) {
            $status = 0;
        }
        failFrom($s, $e.kind, $e.message, $status);
    }
    return;
}
