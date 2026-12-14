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
[Beyond the common verbs](beyond.md#beyond-the-common-verbs).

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

## Guides

| Page | What it covers |
|---|---|
| [The Store](store.md) | one store over Koofr, Seafile, OneDrive, WebDAV and S3 |
| [The verbs](verbs.md) | put, get, listDir, stat, exists, mkdirAll, remove, move and copy |
| [Where the backends differ](backends.md) | what each service does differently |
| [Beyond the common verbs](beyond.md) | a service's own calls through the backend client a `Store` holds |
| [Errors](errors.md) | the error kinds and what each service's failures become |

## Trademarks

Koofr™ is a trademark of Koofr d.o.o., Seafile™ of Seafile Ltd., Amazon S3™
of Amazon Technologies, Inc. Microsoft™, Microsoft Graph™, OneDrive™ and
SharePoint™ are trademarks of Microsoft Corporation. Other product and
company names may be trademarks of their respective owners. They are used
only to identify the products this deck works with. This deck is an
independent project, not affiliated with, sponsored or endorsed by any of
them.
