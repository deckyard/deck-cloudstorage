<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# @deckyard/cloudstorage

One file API over five kinds of storage, so a backup job or a sync script
runs against Koofr™, Seafile™, OneDrive™, a WebDAV server or an S3 bucket
alike: `put`, `get`, `listDir`, `stat`, `exists`, `mkdirAll`, `remove`,
`move` and `copy`. It is a facade: the decks
[`@deckyard/koofr`](https://deckyard.github.io/deck-koofr/),
[`@deckyard/seafile`](https://deckyard.github.io/deck-seafile/) and
[`@deckyard/onedrive`](https://deckyard.github.io/deck-onedrive/) and
Jennifer's bundled `webdav` and `s3` modules do the talking; this deck picks
the verb of the right one and makes the answers and the failures look the
same.

Only files and folders are here. Links, shares, trash, versions, search and
quotas differ too much between the services and stay with the backends: see
[Beyond the common verbs](#beyond-the-common-verbs).

- [Cheatsheet](cheatsheet.md): every export
- [Design](design.md): the decisions and their reasons

## Conventions

Snippets assume this import:

```jennifer
import "@deckyard/cloudstorage/" as cloudstorage;
```

`jvc add @deckyard/cloudstorage` vendors the three backend decks too. A
program imports a backend only to build a client with settings `connect`
does not take.

## The Store

A `Store` holds the backend's name and its client. `connect` builds one from
a `Config`, so the backend can come from a configuration file:

```jennifer
use os;

def cfg as cloudstorage.Config;
$cfg.backend = "webdav";
$cfg.url = "https://cloud.example.com/remote.php/dav/files/alice";
$cfg.user = "alice";
$cfg.secret = os.getEnv("DAV_PASSWORD");
def s as cloudstorage.Store init cloudstorage.connect($cfg);
```

| Backend | `url` | `user` / `secret` | `space` | Also |
|---|---|---|---|---|
| `koofr` | "" for Koofr's own service | e-mail and app password, or a token | mount id, "" for the primary one | |
| `seafile` | the server | login and password, or an account token | library id | |
| `onedrive` | "" for Microsoft Graph™ | unused | drive id, "" for the user's own | `tenant`, `clientId`, `tokenFile` |
| `webdav` | the base URL every path is below | Basic credentials, or a bearer token | unused | |
| `s3` | the endpoint | access key id and secret key | bucket | `region` |

A field the backend does not use must be "": a misplaced setting is an error,
not ignored. OneDrive's token file comes from the onedrive deck's sign-in
(the device code flow, then `oauth.save`); `connect` reads it and writes
refreshed tokens back.

For a CA certificate, timeouts, retries, plain http on a LAN or a library API
token, build the client with the backend as it describes and wrap it:

```jennifer
import "@deckyard/seafile/" as seafile;

def c as seafile.Client init seafile.client("https://seafile.lan");
$c = seafile.withTimeout(seafile.withToken($c, $token), 60000);
def s as cloudstorage.Store init cloudstorage.fromSeafile($c, $libraryId);
```

`withRoot` roots a store at one of its folders; paths and entries are then
relative to it:

```jennifer
def backups as cloudstorage.Store init cloudstorage.withRoot($s, "/backups/db");
cloudstorage.put($backups, "/2026-12-09.sql", $dump);
```

## The verbs

```jennifer
use encoding;
use io;

cloudstorage.put($s, "/docs/a.txt", encoding.encode("utf-8", "hello"));
for (def e in cloudstorage.listDir($s, "/docs")) {
    io.printf("%s %d %d\n", $e.path, $e.size, $e.modified);
}
cloudstorage.copy($s, "/docs/a.txt", "/archive/2026/a.txt");
cloudstorage.move($s, "/docs/a.txt", "/docs/b.txt");
def back as bytes init cloudstorage.get($s, "/docs/b.txt", 0);
cloudstorage.remove($s, "/archive");
```

The verbs behave the same on every backend:

| Verb | On every backend |
|---|---|
| `put` | replaces a file of that name; makes missing folders; refuses a folder in the way |
| `get` | at most `maxBytes` (0 for 64 MiB, `math.MAX_INT` for none), else `"limit"` |
| `listDir` | the folder's entries sorted by name, each with its full path |
| `stat` | a file or folder; the store's root without a request |
| `mkdirAll` | a folder that exists is left alone |
| `remove` | a file, or a folder with everything in it; a missing path is 404 |
| `move`, `copy` | the target is the full new path, it must not exist (409), its folders are made; the source must exist (404) |

## Where the backends differ

| | Koofr | Seafile | OneDrive | WebDAV | S3 |
|---|---|---|---|---|---|
| `remove` | to the trash | to the trash | to the recycle bin | for good | for good |
| folders | real | real | real | real | key prefixes; `mkdirAll` writes a `<key>/` marker |
| `etag` | MD5 hash | object id | `cTag` | `ETag` | `ETag` |
| `move` of a folder | one request | one request | one request | one request | a copy and a delete per object |
| a folder's `stat` / `exists` | one request | two | one | one | the whole bucket listing (see below) |

- **S3 has no folders.** A folder is the set of keys that start with its
  path and `/`; it exists while one such key does, and `listDir` shows the
  first segment of a longer key as a folder. The bundled `s3` module lists a
  whole bucket and takes no prefix, so every folder operation reads every
  page of the bucket, at most `S3_MAX_PAGES` (a million keys); past that it
  is `"limit"`. A folder `move` copies each object and deletes the sources
  only once every copy is made; a failure on the way leaves the copies.
- **Seafile moves keep the name.** Its move and copy take a target folder.
  A move to another name renames before or after the move, whichever name
  is free, and refuses (409) when both are taken. A copy to another name is
  staged in a fresh hidden folder (`.cloudstorage-<uuid>`) in the target
  folder, renamed there and moved out; the stage goes to the trash.
- **OneDrive copies in the background.** `copy` waits for the copy to
  finish (five minutes at most, then `"timeout"`). `put` over 4 MiB writes the
  data to a private temporary folder to send it through an upload session.
- **WebDAV `put`** tries the upload first and makes the folders only when
  the server answers 409 (a missing parent).

## Errors

Every failure is a `CloudstorageError`: kind `"cloudstorage"`, the HTTP
`status` (0 for a local check), the `backend`, and the backend's own message
(`koofr: GET ...: HTTP 403: ...`). A failure of another kind inside a
backend, such as OneDrive's refused token refresh (`"oauth"`), gets the
backend and that kind in front of its message. The deck's own checks start
`cloudstorage: `.

```jennifer
use io;

try {
    cloudstorage.move($s, "/inbox/a.txt", "/done/a.txt");
} catch (e) {
    if ($e.kind == cloudstorage.ERROR_KIND and $e.status == 409) {
        io.printf("already moved\n");
    } else {
        throw $e;
    }
}
```

The generic kinds pass through untouched: `"limit"` (a file over
`maxBytes`, a listing past its cap), `"timeout"`, `"closed"`, `"cancelled"`
and `"net"` (a `net.NetError` of a refused, reset or unreachable
connection). The deck does not retry; the backends' own retry settings
apply.

## Beyond the common verbs

The `Store` keeps the backend's client in a field of its type, so anything
else is one `match` away:

```jennifer
use io;
import "@deckyard/koofr/" as koofr;

match ($s.backend) {
    when "koofr" {
        def link as koofr.Link init koofr.createLink($s.koofr, $s.mount, "/docs/a.txt");
        io.printf("%s\n", $link.url);
    }
}
```

## Trademarks

Koofr™ is a trademark of Koofr d.o.o., Seafile™ of Seafile Ltd., Amazon S3™
of Amazon Technologies, Inc. Microsoft™, Microsoft Graph™, OneDrive™ and
SharePoint™ are trademarks of Microsoft Corporation. Other product and
company names may be trademarks of their respective owners. They are used
only to identify the products this deck works with. This deck is an
independent project, not affiliated with, sponsored or endorsed by any of
them.
