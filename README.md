# @deckyard/cloudstorage

[![test](https://github.com/deckyard/deck-cloudstorage/actions/workflows/test.yml/badge.svg)](https://github.com/deckyard/deck-cloudstorage/actions/workflows/test.yml)
[![Documentation](https://img.shields.io/badge/docs-github%20pages-blue)](https://deckyard.github.io/deck-cloudstorage/)
[![release](https://img.shields.io/github/v/release/deckyard/deck-cloudstorage)](https://github.com/deckyard/deck-cloudstorage/releases/latest)

One file API over Koofr™, Seafile™, OneDrive™, WebDAV and S3 for a
[Jennifer](https://jennifer-lang.dev/) program: `put`, `get`, `listDir`,
`stat`, `exists`, `mkdirAll`, `remove`, `move` and `copy`, with the same
behaviour and the same errors on every backend. A facade over the
`@deckyard/koofr`, `@deckyard/seafile` and `@deckyard/onedrive` decks and
Jennifer's bundled `webdav` and `s3` modules.

**[Documentation](https://deckyard.github.io/deck-cloudstorage/)**

## Install

```sh
jvc add @deckyard/cloudstorage
```

This vendors the deck and its three backend decks to
`vendor/deckyard/`. Without `jvc`, unpack the `src/` subtree of each release
archive (`deckyard-cloudstorage-<version>.tar.gz`, and the backends') there.

## Usage

```jennifer
use encoding;
use io;
use os;
import "@deckyard/cloudstorage/" as cloudstorage;

def cfg as cloudstorage.Config;
$cfg.backend = "s3";
$cfg.url = "https://s3.eu-central-1.amazonaws.com";
$cfg.region = "eu-central-1";
$cfg.user = os.getEnv("S3_KEY");
$cfg.secret = os.getEnv("S3_SECRET");
$cfg.space = "backups";
def s as cloudstorage.Store init cloudstorage.connect($cfg);

cloudstorage.put($s, "/notes/today.txt", encoding.encode("utf-8", "hello"));
for (def e in cloudstorage.listDir($s, "/notes")) {
    io.printf("%s %d\n", $e.path, $e.size);
}
```

## Requirements

Jennifer 0.30.0 or newer, the default `jennifer` binary (not
`jennifer-tiny`), and the network (`net`). OneDrive needs a token file from
the onedrive deck's sign-in.

## Development

```sh
tools/vendor-deps.sh                      # once: the backend decks into vendor/
tools/check-all.sh                        # the full gate, as CI runs it
jennifer test src/cloudstorage_test.j     # the conformance suite
tools/check-docs.sh                       # docs against the code
tools/pack.sh dist                        # build the release archive
```

## Licence

LGPL-3.0-only, see [LICENSE](LICENSE). Copyright (C) 2026 mplx &lt;mplx@jennifer-lang.dev&gt;.

`tools/check-headers.sh` checks every source file's SPDX header against
`deck.toml`.

## Trademarks

Koofr™ is a trademark of Koofr d.o.o., Seafile™ of Seafile Ltd., Amazon S3™
of Amazon Technologies, Inc. Microsoft™, Microsoft Graph™, OneDrive™ and
SharePoint™ are trademarks of Microsoft Corporation. Other product and
company names may be trademarks of their respective owners. They are used
only to identify the products this deck works with. This deck is an
independent project, not affiliated with, sponsored or endorsed by any of
them.
