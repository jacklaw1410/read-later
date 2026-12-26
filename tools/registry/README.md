# Pack registry

The dictionary pack is served from Cloudflare R2. `RegistryClient` in `ReadLaterPacks` reads the public base URL `https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev` and the pack id `dictionary.en-zh-HK.lexical`.

## Layout

```text
packs/dictionary.en-zh-HK.lexical/manifest.json
packs/dictionary.en-zh-HK.lexical/<version>/dictionary.en-zh-HK.lexical.pack.gz
```

- The archive path carries the version. Treat a published version as immutable; installed packs do not re-fetch their archive.
- The manifest path does not carry the version. It points at the current version and is uploaded with `Cache-Control: public, max-age=300`.
- The manifest has no download URL. The client builds the archive URL from the base URL, pack id and version.

## Publish

`publish.sh` takes a pack directory containing `<id>.manifest.json` and `<id>.pack.gz` for each pack. `BUCKET` defaults to `read-later-dev`; `WRANGLER` overrides the `wrangler` binary.

```bash
BUCKET=read-later-dev tools/registry/publish.sh <pack-dir>
```

For each manifest, the script:

1. reads `id`, `version`, `size_bytes` and `sha256`;
2. checks the archive exists and matches the manifest size and SHA-256;
3. uploads the archive to `packs/<id>/<version>/<id>.pack.gz` with `application/gzip`;
4. uploads the manifest to `packs/<id>/manifest.json` with `application/json` and a five-minute cache lifetime.

The uploads use `wrangler r2 object put ... --remote` and do not check whether an object already exists. The script overwrites an existing key. Do not publish an already-published version through it.

## App install path

`PackRegistry` in the app implements the network path:

- On init it opens the installed pack index if the stored version and SQLite file exist.
- `checkForUpdate()` fetches the manifest at most every 300 seconds when a pack is installed, checks the pack id, allowlist kind and minimum app version, and offers an update when the remote version is newer.
- `startInstall()` fetches the manifest, checks the allowlist (`dictionary.en-zh-HK.lexical` and the app version), downloads or resumes the archive through `PackInstaller`, checks the download size and SHA-256, builds the SQLite index, then opens `PackIndexStore` and saves the installed version.
- Paused downloads survive in memory and resume with the installer state.
- Lookup uses the installed pack index when present, then falls back to the bundled `demo-pack.tsv` when no entry is found.

## Release check

After publishing, fetch the manifest and archive from the public URL and compare status, size and SHA-256 with the manifest:

```bash
BASE=https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev
curl -fsS "$BASE/packs/dictionary.en-zh-HK.lexical/manifest.json" | python3 -m json.tool
curl -fsS "$BASE/packs/dictionary.en-zh-HK.lexical/<version>/dictionary.en-zh-HK.lexical.pack.gz" -o /tmp/pack.gz
wc -c < /tmp/pack.gz
shasum -a 256 /tmp/pack.gz
```

The public `r2.dev` address is a development endpoint and is rate-limited; production needs a custom domain.
