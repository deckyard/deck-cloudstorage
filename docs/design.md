# Design

## Scope

One file API over Koofr™, Seafile™, OneDrive™ (and SharePoint™ document
libraries), WebDAV and S3: `put`, `get`, `listDir`, `stat`, `exists`,
`mkdirAll`, `remove`, `move` and `copy`, the verbs every one of them can do.
Links, shares, trash, versions, locks, search, quotas and metadata differ
too much to normalise and stay in the backends, reached through the client
the `Store` holds. Streaming transfers are out: `get` and `put` hold a file
in memory, as the backends' own byte verbs do.

The deck is a facade over the decks `@deckyard/koofr`, `@deckyard/seafile`
and `@deckyard/onedrive` and the bundled `webdav` and `s3` modules, as
`@deckyard/codehost` is over the forges.

## Decisions

- **A facade, not a sixth client.** The backends already handle
  authentication, paging, caps, retries and their error structs; the
  facade only routes, normalises and fills the gaps between them.
- **`Store` holds the backend's own client** in a field of its type, with
  the space it works in (Koofr mount, Seafile library, S3 bucket). Every
  verb switches on `backend`; a zero `Store` is refused before anything is
  sent.
- **`connect(Config)`** builds the client inside the deck from a backend
  name and plain strings, so a program imports only this deck and takes
  the backend from a configuration file. A field the chosen backend does
  not use must be "": a misplaced setting fails instead of being ignored.
  Settings `Config` does not carry (CA certificates, timeouts, retries,
  plain http, a Seafile library token) go through the `from*`
  constructors.
- **One path model.** Absolute paths with no empty, `.` or `..` segment, no
  trailing `/` and no control character, checked before any request.
  `withRoot` puts a folder of the backend in front of every path, and entry
  paths stay relative to it. `listDir` builds each entry's path from the
  folder asked for, not from the path the service reports, and refuses a name
  that is no single path segment.
- **One behaviour per verb**, whatever the backend does natively:
  - `put` replaces (Koofr `overwrite`, Seafile `replace`, Graph
    `conflictBehavior=replace`; WebDAV and S3 replace anyway) and makes
    missing folders: one `mkdirAll` of the parent first on Koofr and
    Seafile (one request when it exists); on WebDAV only after a 409 (RFC
    4918's answer for a missing parent), since its `mkdirAll` costs a
    request per level; OneDrive and S3 need none. A backend that stored the
    file under another name is a 409, except in another case on OneDrive,
    which ignores case and keeps the name of the file it replaces.
  - `move` and `copy` take the full target path. The source must exist
    (404) and the target must not (409): checked first on every backend,
    because Seafile picks a free name instead of refusing and S3 overwrites
    silently. The target's folders are made.
  - `remove` of a missing path is a 404. Seafile and S3 delete a missing
    name without complaint, so the deck asks first there.
  - `stat` of the root answers without a request: no backend reports the
    root of a Koofr mount, a Seafile library or a bucket in the shape of
    its other items.
- **Normalised entries.** `modified` in Unix seconds (Koofr reports
  milliseconds, OneDrive and S3 ISO 8601, S3's HEAD an HTTP date); folders
  have size 0 and no tag (OneDrive reports a folder's total size).
  `etag` is each backend's content tag: Koofr's MD5, Seafile's object id,
  OneDrive's `cTag` (not `eTag`, which also changes with metadata), the
  WebDAV and S3 `ETag`. `listDir` sorts by name.
- **S3 folders are key prefixes.** A folder exists while a key starts with
  its path and `/`; `mkdirAll` writes the zero-byte `<key>/` marker the S3
  consoles use, after a HEAD refuses a file in the way. `listDir` turns the
  first segment of a longer key into a folder entry and refuses a key it
  cannot name (an empty segment) and a name that is both an object and a
  folder, rather than hide either. A folder `move` or `copy` copies every
  object (server side) and a move deletes the sources only after the last
  copy.
- **S3 writes keep a name a file or a folder.** S3 stores `docs` next to
  `docs/a.txt`, and `listDir` then refuses the parent for good. So `put`,
  `mkdirAll`, `move` and `copy` send a HEAD for each folder above the target
  (409 when one is an object), and `put` reads one page of the keys under the
  target (409 when there is one): 1 + depth requests more per `put`.
  Checking only the direct parent would be cheaper and leave the state
  possible. Two clients writing at once can still make it. The check is on
  unless `skipS3NameCheck` is set: a write-only key (backup uploads) gets 403
  on the HEAD and the listing.
- **S3 `get` checks the size first.** A HEAD compares `Content-Length` with
  `maxBytes` before the download, so an object over the cap is refused
  without reading it; the download itself (`s3.getBytes`) stops at the
  same cap, since an object can grow in between.
- **Seafile renames around its moves.** Seafile moves and copies into a
  folder and keeps the name, picking a free one when it is taken. A move
  to another name is a rename in place; across folders, a rename before
  the move when the new name is free at the source, else after it when the
  old name is free at the target, else 409. A copy to another name goes
  into a fresh `.cloudstorage-<uuid>` folder in the target folder, is
  renamed there and moved out; the stage is removed afterwards (to the
  trash), also on failure. Every rename's result is checked against the
  name asked for.
- **OneDrive.** `get` is the onedrive deck's in-memory
  `downloadBytesWith`, the cap passed through. The deck sends uploads over
  4 MiB only from a file, so a large `put` goes through a private (`0700`)
  temporary folder that is removed on every path out. `copy` waits on
  Graph's copy monitor.

## Errors

Every failure is one struct, `CloudstorageError{kind, message, status,
backend}`, kind `"cloudstorage"` (`ERROR_KIND`). It is rebuilt from the
backend's own struct (`KoofrError`, `SeafileError`, `OneDriveError`,
`WebdavError`, `S3Error`): the message stays as the backend wrote it,
`status` is the HTTP status. S3 answers are status values, not errors, in
the `s3` module; the deck throws `s3.errorOf` of every non-2xx answer. A
failure of another kind inside a backend (OneDrive's `"oauth"` and `"fs"`,
an interpreter error) gets the backend and that kind in front of its
message. The deck's own checks start `cloudstorage: `, status 0, or 404 and
409 where they stand for a missing path or a taken target.

The generic kinds `"limit"`, `"timeout"`, `"closed"`, `"cancelled"` and
`"net"` pass through untouched. The catch block is the same in every verb
and stays inline: a caught struct cannot be handed to a helper typed
`Error`, and a user function cannot take `any`.

## Security and limits

- Credentials go only where the backends send them; every backend refuses
  plain http to another machine unless its client allows it, and
  `connect` never does.
- `get` takes at most `maxBytes`: 0 for `DOWNLOAD_LIMIT` (64 MiB),
  `math.MAX_INT` for none; a negative value is refused. Over it is
  `"limit"`.
- S3 listings stop at `S3_MAX_PAGES` pages (`"limit"`); other page caps and
  reply caps are the backends'.
- Paths are checked before any request; the S3 key of a path is the path
  without its leading `/`.
- The temporary file of a large OneDrive `put` lives in a fresh owner-only
  folder, removed when the verb ends.

## Testing and validation

- `src/cloudstorage_test.j` is a conformance suite: every verb runs against
  a loopback fake of each backend, given that backend's canned replies, and
  must send the expected requests and produce the same normalised value
  from all five. A verb runs through a dispatcher that catches its failure,
  and the fake records requests on a channel, so a wrong request count
  fails a test instead of hanging it.
- Covered as well: 404 and 409 on every backend, a file or folder in the way
  of an S3 write, the cap (`"limit"`) on
  every backend, `"net"` from a closed port on every backend, OneDrive's
  refused token refresh, roots, `connect` for every backend (Koofr's
  primary mount, Seafile's login, OneDrive's token file), the Seafile move
  and copy routes, S3 folders (markers, nested keys, paging, refused keys,
  folder move and remove, a copy failure that stops before any delete), a
  OneDrive upload session, the WebDAV retry after 409, and the local
  checks.
- The overlay passes from a bare copy of `src/` plus `vendor/`.
- Not run against the live services.

## Known limitations and open questions

- An S3 folder operation reads every key under the folder, the whole
  subtree: `listDir` does not pass a `delimiter`, and a folder's `stat`
  or `exists` lists the folder rather than asking for one key.
- Moves and copies are not atomic on S3 or across Seafile's rename steps:
  a failure part way leaves copies, or a renamed source.
- The existence checks before `move`, `copy` and `remove` race with other
  clients.
- An S3 copy is one `CopyObject`, at most 5 GB per object.
- A large OneDrive `put` needs room for the file in the temporary folder.

## Dependencies on the interpreter

Floor `>=0.31.0`, capability `net`, for the options argument of `s3.getBytes`,
`s3.listObjects` and `webdav.get`. `[decks]`: `@deckyard/koofr` `>=0.7.0`,
`@deckyard/seafile` `>=0.5.0`, `@deckyard/onedrive` `>=0.2.1`, the
releases this version is tested against. The backends
are vendored from their released tags. From the interpreter: the bundled
`webdav` and `s3` modules, `fs.makeTempDir`, `uuid.v4`, declared return
types.
