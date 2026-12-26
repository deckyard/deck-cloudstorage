# Beyond the common verbs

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
