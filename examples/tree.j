#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0
# pragma-jennifer-capability: net

/**
 * Print a folder of any store as a tree, with sizes. The same code runs on
 * every backend; the store comes from the environment:
 *
 *   CLOUD_BACKEND=webdav CLOUD_URL=https://dav.example.com/files/alice \
 *   CLOUD_USER=alice CLOUD_SECRET=... jennifer run examples/tree.j /docs
 *
 * CLOUD_BACKEND, CLOUD_URL, CLOUD_USER, CLOUD_SECRET, CLOUD_SPACE,
 * CLOUD_REGION, CLOUD_TENANT, CLOUD_CLIENT_ID and CLOUD_TOKEN_FILE fill the
 * `cloudstorage.Config` fields of the same names; unset ones stay "".
 */
use convert;
use io;
use os;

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

/**
 * Print a folder's entries, and theirs below them.
 *
 * @param s {cloudstorage.Store} the store
 * @param path {string} the folder
 * @param depth {int} how far to indent
 */
func show(s as cloudstorage.Store, path as string, depth as int) as null {
    for (def e in cloudstorage.listDir($s, $path)) {
        def indent as string init io.sprintf("%s|pad=" + convert.toString($depth * 2), "");
        if ($e.isDir) {
            io.printf("%s%s/\n", $indent, $e.name);
            show($s, $e.path, $depth + 1);
        } else {
            io.printf("%s%s  %d bytes\n", $indent, $e.name, $e.size);
        }
    }
    return;
}

def root as string init "/";
if (len(os.ARGS) > 1) {
    $root = os.ARGS[1];
}
show(storeFromEnv(), $root, 0);
