# cloudstorage cheatsheet

Every export of `@deckyard/cloudstorage`. Guides are listed in
[the introduction](index.md).

```jennifer
import "@deckyard/cloudstorage/" as cloudstorage;
```

Every verb takes a `Store` first and throws a `CloudstorageError` (kind
`"cloudstorage"`, with the HTTP `status` and the `backend`) when it fails;
the generic kinds `"limit"`, `"timeout"`, `"closed"`, `"cancelled"` and
`"net"` (a network failure, a `net.NetError`) pass through as the backend
threw them. A path is absolute in the store (`/docs/a.txt`, `/` for its
root) with no empty, `.` or `..` segment and no trailing `/`. A missing path
is status 404 on every backend, an existing target of `move` or `copy` 409.

## Constants

| Constant | Value | Meaning |
|---|---|---|
| `ERROR_KIND` | `"cloudstorage"` | the `kind` of every error of the deck's own |
| `BACKENDS` | `["koofr", "seafile", "onedrive", "webdav", "s3"]` | the backends a `Store` can hold |
| `DOWNLOAD_LIMIT` | `67108864` | the largest file `get` accepts with `maxBytes` 0 (64 MiB) |
| `S3_MAX_PAGES` | `1000` | the most listing pages (1000 keys each) one S3 folder listing reads |

## Types

A literal of a deck struct names every field without a default, so build `Config` from the
zero value: `def cfg as cloudstorage.Config;` then set fields.

### `Store`

A storage backend and its client. Only the fields of its backend are set;
the client there is the escape hatch for everything this deck does not
cover.

| Field | Meaning |
|---|---|
| `backend as string` | one of `BACKENDS` |
| `root as string` | the folder of the backend the store's `/` stands for; `/` for the backend's root |
| `koofr as koofr.Client` | the Koofr™ client |
| `mount as string` | the Koofr mount id |
| `seafile as seafile.Client` | the Seafile™ client |
| `library as string` | the Seafile library id; "" for a library API token client |
| `onedrive as onedrive.Client` | the OneDrive™ client, its drive chosen |
| `webdav as webdav.Client` | the WebDAV client |
| `s3 as s3.Client` | the S3 client |
| `bucket as string` | the S3 bucket |
| `skipS3NameCheck as bool` | `false`; `true` lets S3 writes skip the file-or-folder check, see [Backends](backends.md) |

### `Config`

What `connect` builds a `Store` from. A field the backend does not use must
be "".

| Field | Meaning |
|---|---|
| `backend as string` | one of `BACKENDS` |
| `url as string` | the base URL; "" for Koofr's own service and for Microsoft Graph™; the endpoint for S3 |
| `user as string` | Koofr e-mail, Seafile login, WebDAV user, S3 access key id; "" to use `secret` as a token |
| `secret as string` | the password, app password, token or S3 secret key |
| `space as string` | Koofr mount id ("" for the primary one), Seafile library id, OneDrive drive id ("" for the user's own), S3 bucket |
| `region as string` | the S3 signing region |
| `tenant as string` | the OneDrive tenant: `common`, `consumers`, `organizations`, a tenant id or a domain |
| `clientId as string` | the OneDrive application id |
| `tokenFile as string` | the OneDrive token file; refreshed tokens are saved back |
| `root as string` | the folder the store is rooted at; "" or `/` for the backend's root |
| `skipS3NameCheck as bool` | `false`; `true` lets S3 writes skip the file-or-folder check, see [Backends](backends.md) |

| Backend | Needs | Takes |
|---|---|---|
| `koofr` | | `url`, `user` + `secret` (app password) or `secret` (token), `space` |
| `seafile` | `url`, `space` | `user` + `secret` (logs in) or `secret` (account token) |
| `onedrive` | `tenant`, `clientId`, `tokenFile` | `url` (another Graph URL), `space` (a drive id) |
| `webdav` | `url` | `user` + `secret` (Basic) or `secret` (bearer token) |
| `s3` | `url`, `region`, `space` | `user` + `secret` (the key pair), `skipS3NameCheck` |

### `CloudstorageError`

A failed request or a refused value.

| Field | Meaning |
|---|---|
| `kind as string` | always `"cloudstorage"` (`ERROR_KIND`) |
| `message as string` | what failed, starting with who reported it: `koofr: `, `seafile: `, `onedrive: `, `webdav: `, `s3: ` or `cloudstorage: ` |
| `status as int` | the HTTP status; 404 a missing path, 409 an existing target or a file in the way; 0 when no answer was read and for a local check |
| `backend as string` | the backend of the `Store`; "" for a `Store` built without a constructor |

### `Entry`

A file or folder.

| Field | Meaning |
|---|---|
| `path as string` | the path in the store; `/` for its root |
| `name as string` | the last segment; "" for the root |
| `isDir as bool` | whether it is a folder |
| `size as int` | bytes; 0 for a folder |
| `modified as int` | the last change, Unix seconds; 0 when not reported (an S3 folder) |
| `etag as string` | an opaque tag that changes with the content; "" for a folder; comparable only within one backend |

## Stores

| Function | Returns | Does |
|---|---|---|
| `cloudstorage.connect(cfg as Config)` | `Store` | a store by backend name, the client built here; Koofr without `space` asks for the primary mount, Seafile with `user` logs in |
| `cloudstorage.fromKoofr(c as koofr.Client, mountId as string)` | `Store` | a store on a Koofr mount |
| `cloudstorage.fromSeafile(c as seafile.Client, libraryId as string)` | `Store` | a store on a Seafile library; "" only with a library API token |
| `cloudstorage.fromOnedrive(c as onedrive.Client)` | `Store` | a store on the client's drive |
| `cloudstorage.fromWebdav(c as webdav.Client)` | `Store` | a store on a WebDAV server |
| `cloudstorage.fromS3(c as s3.Client, bucket as string)` | `Store` | a store on an S3 bucket |
| `cloudstorage.withRoot(s as Store, path as string)` | `Store` | the store rooted at one of its folders; not checked or made |

## Files and folders

| Function | Returns | Does |
|---|---|---|
| `cloudstorage.stat(s as Store, path as string)` | `Entry` | one file or folder; the root without a request |
| `cloudstorage.exists(s as Store, path as string)` | `bool` | whether it exists; `/` always |
| `cloudstorage.listDir(s as Store, path as string)` | `list of Entry` | a folder's entries, sorted by name |
| `cloudstorage.get(s as Store, path as string, maxBytes as int)` | `bytes` | download; `maxBytes` 0 for `DOWNLOAD_LIMIT`, `math.MAX_INT` for none; over it is `"limit"` |
| `cloudstorage.put(s as Store, path as string, data as bytes)` | - | upload, replacing a file of that name and making missing folders |
| `cloudstorage.mkdirAll(s as Store, path as string)` | - | a folder and its missing parents; an existing one is kept |
| `cloudstorage.remove(s as Store, path as string)` | - | delete a file, or a folder with everything in it; not `/` |
| `cloudstorage.move(s as Store, source as string, target as string)` | - | move or rename; the target must not exist, its folders are made |
| `cloudstorage.copy(s as Store, source as string, target as string)` | - | copy; the target must not exist, its folders are made |
