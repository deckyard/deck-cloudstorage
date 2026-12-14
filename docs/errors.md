<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Errors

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
