#!/usr/bin/env python3
"""Build `catalog.json`, the pinned list of translation models Rimu may download.

Reads Mozilla's model registry (the JSON behind Firefox Translations), picks
one model for each language pair, downloads every file of it once, and records
its address, size and SHA-256 hash, compressed and unpacked. Rimu downloads
only what this file lists and refuses a file whose size or hash differs.

Usage: make-catalog.py REGISTRY_JSON OUTPUT_JSON [MIRROR_URL]
Input: a saved copy of `<bucket>/db/models.json`, and the address of the
release that mirrors the files (see `mirror-models.py`), which the app then
downloads from. Output: the catalog.
"""

from __future__ import annotations

import concurrent.futures
import hashlib
import json
import sys
import urllib.request
import zlib

# Preference among the variants of one pair: the released desktop model first.
STATUS_ORDER = ["Release Desktop", "Release", "Release Android", "Nightly", None]


def pick(variants: list[dict]) -> dict:
    """Return the preferred variant of one language pair.

    Input: the registry's list of variants. Output: the one with the best
    release status; a status the list above does not know sorts last.
    """

    def rank(variant: dict) -> int:
        status = variant.get("releaseStatus")
        return STATUS_ORDER.index(status) if status in STATUS_ORDER else len(STATUS_ORDER)

    return min(variants, key=rank)


def measure(url: str) -> dict:
    """Download one gzip file and return its sizes and hashes.

    Input: the file's address. Output: `gzSize`, `gzSha256`, `size` and
    `sha256` (of the unpacked bytes). Nothing is kept on disk.
    """
    packed, plain = hashlib.sha256(), hashlib.sha256()
    packed_size = plain_size = 0
    unpack = zlib.decompressobj(16 + zlib.MAX_WBITS)
    request = urllib.request.Request(url, headers={"User-Agent": "catalog-builder"})
    with urllib.request.urlopen(request, timeout=120) as response:
        while chunk := response.read(1 << 20):
            packed.update(chunk)
            packed_size += len(chunk)
            data = unpack.decompress(chunk)
            plain.update(data)
            plain_size += len(data)
    data = unpack.flush()
    plain.update(data)
    plain_size += len(data)
    return {"gzSize": packed_size, "gzSha256": packed.hexdigest(), "size": plain_size, "sha256": plain.hexdigest()}


def entry(base_url: str, pair: str, variant: dict) -> dict:
    """Return the catalog entry of one pair.

    Inputs: the bucket address, the pair's key (`ru-en`) and its chosen
    variant. Output: the entry with one measured record for each file. Raises
    when the registry's own hash of the model disagrees with the download.
    """
    files = {}
    for role, record in sorted(variant["files"].items()):
        measured = measure(f"{base_url}/{record['path']}")
        expected = record.get("uncompressedHash")
        if expected and expected != measured["sha256"]:
            raise ValueError(f"{pair} {role}: registry hash {expected} but got {measured['sha256']}")
        files[role] = {"path": record["path"], **measured}
    return {
        "from": variant["sourceLanguage"],
        "to": variant["targetLanguage"],
        "architecture": variant["architecture"],
        "files": files,
    }


def main(registry_path: str, output_path: str, mirror_url: str | None) -> None:
    """Write the catalog for every pair of the registry.

    Inputs: the saved registry, the output path and the mirror's address, if
    there is one. Output: none; the file is written, pairs sorted by key.
    """
    with open(registry_path, encoding="utf-8") as handle:
        registry = json.load(handle)
    base_url = registry["baseUrl"]
    chosen = {pair: pick(variants) for pair, variants in registry["models"].items()}
    models = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        futures = {pool.submit(entry, base_url, pair, variant): pair for pair, variant in chosen.items()}
        for future in concurrent.futures.as_completed(futures):
            pair = futures[future]
            models[pair] = future.result()
            print(f"{len(models)}/{len(futures)} {pair}", flush=True)
    catalog = {"registryGenerated": registry["generated"], "baseUrl": base_url}
    if mirror_url:
        catalog["mirrorUrl"] = mirror_url.rstrip("/")
    catalog["models"] = dict(sorted(models.items()))
    with open(output_path, "w", encoding="utf-8") as handle:
        json.dump(catalog, handle, indent=1, ensure_ascii=False)
        handle.write("\n")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else None)
