<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# The verbs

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
