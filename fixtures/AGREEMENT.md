# Fixture agreement

The page fixture corpus lives in `fixtures/pages/` and is indexed by `fixtures/manifest.json`. The manifest has 20 entries. Each entry has `expected_page_class`; 19 of those 20 match the sibling `*.expected.json` file's `pageClass` value.

## Current disagreement

| File | Manifest `expected_page_class` | `*.expected.json` `pageClass` |
|---|---|---|
| `064-tumblr.html` | `not-an-article` | `unrendered` |

`040-zhihu.html` agrees: both files say `not-an-article`.

## What the validator checks

`python3 tools/contracts/validate.py` does not compare either manifest `expected_page_class` or `*.expected.json` `pageClass` against extracted outcomes. It checks:

- the JSON contract schemas and their valid and invalid fixtures;
- each page's block plan against `contracts/block-plan.v1.json`;
- each block plan's `source` and `source_sha256` against its HTML page;
- each manifest file's existence and SHA-256 hash.

The 064 class disagreement is therefore open and passes the validator. The page class fields remain the expected values for now; do not silently change one field to make the table agree.
