<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# The Store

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

`root`, for every backend, is the folder the store is rooted at; "" or `/`
for the backend's root. A field the backend does not use must be "": a
misplaced setting is an error, not ignored. OneDrive's token file comes from the onedrive deck's sign-in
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
