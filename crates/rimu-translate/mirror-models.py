#!/usr/bin/env python3
"""Copy every model file of `catalog.json` to a release of the mirror repository.

Downloads each file from Mozilla's storage (the catalog's `baseUrl`), checks
its packed SHA-256 against the catalog, and uploads it under its own name to
a GitHub release with the `gh` command, which must be signed in with write
access to the repository. The release must exist. A file that is already in
the directory with the right hash is not downloaded again.

Usage: mirror-models.py CATALOG_JSON DIRECTORY REPOSITORY TAG
Example: mirror-models.py catalog.json /tmp/models rimu-app/translation-models 2026-12-10
"""

from __future__ import annotations

import concurrent.futures
import hashlib
import json
import os
import subprocess
import sys
import urllib.request

# Tries for one download or one upload batch.
ATTEMPTS = 4
# Files handed to one `gh release upload`.
BATCH = 20


def sha256_of(path: str) -> str:
    """Return the SHA-256 of a file, lowercase hex.

    Input: the file's path. Output: its hash.
    """
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(base_url: str, directory: str, record: dict) -> str:
    """Download one file unless a verified copy is there.

    Inputs: the storage address, the directory and the catalog's record of
    the file. Output: the path of the verified file. Raises when no try
    gives the catalog's hash.
    """
    destination = os.path.join(directory, record["path"].rsplit("/", 1)[-1])
    for _ in range(ATTEMPTS):
        if os.path.exists(destination) and sha256_of(destination) == record["gzSha256"]:
            return destination
        request = urllib.request.Request(f"{base_url}/{record['path']}", headers={"User-Agent": "model-mirror"})
        try:
            with urllib.request.urlopen(request, timeout=120) as response, open(destination + ".part", "wb") as out:
                while chunk := response.read(1 << 20):
                    out.write(chunk)
            os.replace(destination + ".part", destination)
        except OSError:
            continue
    raise RuntimeError(f"could not download {record['path']} with the catalog's hash")


def upload(repository: str, tag: str, paths: list[str]) -> None:
    """Upload files to the release, replacing ones of the same name.

    Inputs: the repository (`owner/name`), the release's tag and the files.
    Output: none. Raises when a batch fails on every try.
    """
    for start in range(0, len(paths), BATCH):
        command = ["gh", "release", "upload", tag, "--repo", repository, "--clobber", *paths[start : start + BATCH]]
        for _ in range(ATTEMPTS):
            if subprocess.run(command, check=False).returncode == 0:
                break
        else:
            raise RuntimeError(f"could not upload the files from {paths[start]} on")
        print(f"uploaded {min(start + BATCH, len(paths))}/{len(paths)}", flush=True)


def main(catalog_path: str, directory: str, repository: str, tag: str) -> None:
    """Mirror every file of the catalog.

    Inputs: the catalog, a directory for the files, the repository and the
    release's tag. Output: none.
    """
    with open(catalog_path, encoding="utf-8") as handle:
        catalog = json.load(handle)
    records = [record for model in catalog["models"].values() for record in model["files"].values()]
    os.makedirs(directory, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        paths = list(pool.map(lambda record: fetch(catalog["baseUrl"], directory, record), records))
    upload(repository, tag, sorted(paths))


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
