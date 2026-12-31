# Where the backends differ

| | Koofr | Seafile | OneDrive | WebDAV | S3 |
|---|---|---|---|---|---|
| `remove` | to the trash | to the trash | to the recycle bin | for good | for good |
| folders | real | real | real | real | key prefixes; `mkdirAll` writes a `<key>/` marker |
| `etag` | MD5 hash | object id | `cTag` | `ETag` | `ETag` |
| `move` of a folder | one request | one request | one request | one request | a copy and a delete per object |
| a folder's `stat` / `exists` | one request | two | one | one | a listing of the folder's keys (see below) |

- **S3 has no folders.** A folder is the set of keys that start with its
  path and `/`; it exists while one such key does, and `listDir` shows the
  first segment of a longer key as a folder. A folder operation lists the
  keys under the folder (`s3.listObjectsWith` with its prefix), the whole
  subtree and not one level, at most `S3_MAX_PAGES` pages (a million keys);
  past that it is `"limit"`. A folder `move` copies each object and deletes the sources
  only once every copy is made; a failure on the way leaves the copies.
  Every write asks first whether the name would be both a file and a folder,
  which a bucket allows and no listing of the parent could show: one HEAD per
  folder above the path, and for `put` one listing page of the keys under it.
  A conflict is 409. The key pair needs read and list permission for `put`
  and `mkdirAll` too. With `skipS3NameCheck` set (on the `Config`, or on the
  `Store` from `fromS3`) these two only write, one request each, so a
  write-only key works; a name can then become both, and `listDir` of its
  parent fails. `move` and `copy` read their source and target either way.
- **Seafile moves keep the name.** Its move and copy take a target folder.
  A move to another name renames before or after the move, whichever name
  is free, and refuses (409) when both are taken. A copy to another name is
  staged in a fresh hidden folder (`.cloudstorage-<uuid>`) in the target
  folder, renamed there and moved out; the stage goes to the trash.
- **OneDrive copies in the background.** `copy` waits for the copy to
  finish (five minutes at most, then `"timeout"`). Names ignore case: a `put`
  of `a.txt` over `A.txt` replaces it and keeps the name `A.txt`. `put` over 4 MiB writes the
  data to a private temporary folder to send it through an upload session.
- **WebDAV `put`** tries the upload first and makes the folders only when
  the server answers 409 (a missing parent).
