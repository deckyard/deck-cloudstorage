#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.30.0
# pragma-jennifer-capability: net

/**
 * Upload the files of a local folder into a dated folder of any store, then
 * keep only the newest `keep` backups there:
 *
 *   CLOUD_BACKEND=s3 CLOUD_URL=https://s3.eu-central-1.amazonaws.com \
 *   CLOUD_REGION=eu-central-1 CLOUD_USER=... CLOUD_SECRET=... \
 *   CLOUD_SPACE=backups jennifer run examples/backup.j ./dumps /db 7
 *
 * The store comes from the environment as in `tree.j`.
 */
use fs;
use io;
use convert;
use lists;
use math;
use os;
use time;

import "../src/cloudstorage.j" as cloudstorage;

/**
 * The store the environment describes.
 *
 * @return {cloudstorage.Store} the store
 */
func storeFromEnv() as cloudstorage.Store {
    def cfg as cloudstorage.Config;
    $cfg.backend = os.getEnv("CLOUD_BACKEND");
    $cfg.url = os.getEnv("CLOUD_URL");
    $cfg.user = os.getEnv("CLOUD_USER");
    $cfg.secret = os.getEnv("CLOUD_SECRET");
    $cfg.space = os.getEnv("CLOUD_SPACE");
    $cfg.region = os.getEnv("CLOUD_REGION");
    $cfg.tenant = os.getEnv("CLOUD_TENANT");
    $cfg.clientId = os.getEnv("CLOUD_CLIENT_ID");
    $cfg.tokenFile = os.getEnv("CLOUD_TOKEN_FILE");
    return cloudstorage.connect($cfg);
}

if (len(os.ARGS) != 4) {
    throw Error{kind: "usage", message: "usage: backup.j <local folder> <remote folder> <keep>"};
}
def local as string init os.ARGS[1];
def keep as int init convert.toInt(os.ARGS[3]);
def s as cloudstorage.Store init cloudstorage.withRoot(storeFromEnv(), os.ARGS[2]);

def stamp as string init time.format(time.utc(), "%Y-%m-%dT%H%M%SZ");
for (def name in fs.list($local)) {
    def file as string init $local + "/" + $name;
    if (fs.isFile($file)) {
        cloudstorage.put($s, "/" + $stamp + "/" + $name, fs.readBytes($file));
        io.printf("uploaded %s\n", $name);
    }
}

# The folder names are timestamps, so the oldest sort first.
def runs as list of string init [];
for (def e in cloudstorage.listDir($s, "/")) {
    if ($e.isDir) {
        $runs[] = $e.name;
    }
}
$runs = lists.sort($runs);
for (def i in 0..math.max(0, len($runs) - $keep)) {
    cloudstorage.remove($s, "/" + $runs[$i]);
    io.printf("removed %s\n", $runs[$i]);
}
