# Benchmark operations

This file is the owner runbook for the telemetry benchmark gate. The workflow
files and `tools/telemetrybench` are code; the steps below need repository
administration or the R2 write token, so an agent with a normal installation
token cannot do them.

The workflow is retired from pull request and main-push triggers. It runs only
by manual `workflow_dispatch` for diagnostics; the pull-request performance
gate is the native XCTest workflow in `benchmark.yml`. Deletion of this workflow
and its acceptance path remains with the retirement ticket, #130.

The native benchmark gate is documented in
[`benchmark.md`](benchmark.md). It uses the
`benchmarks/native/v2-xcode27-20261123.0387.2-27B52` prefix and does not read
the objects below. The older `benchmarks/native/v2` prefix is legacy Xcode 16.4
and is not compared across toolchains.

## What lives where

| Object | Key | Written by | Expires |
|---|---|---|---|
| rolling baseline | `benchmarks/v1/latest.json` | `benchmark-baseline` | never |
| published schema | `benchmarks/v1/schema.json` | `benchmark-baseline` | never |
| main record | `benchmarks/v1/records/main/<sha>.json` | `benchmark-baseline` | 180 days |
| override sidecar | `benchmarks/v1/records/overrides/<sha>.json` | `benchmark-baseline` (dispatch) | 180 days |
| acceptance | `benchmarks/v1/records/accepted/<sha>.json` | `benchmark-accept` | 180 days |

Public base: `https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev`.

`latest.json` is written last, after the immutable record. An `unstable` or
`insufficient` measurement writes neither, unless an owner forces the move
(§6). A rerun of a SHA that already has a main record does not rewrite it.

## 1. Environments

Create two environments. Only these two may hold the R2 token.

```bash
REPO=jacklaw1410/read-later

# Writer: default branch only, no reviewers.
gh api -X PUT "repos/$REPO/environments/benchmark-write" --input - <<'JSON'
{"deployment_branch_policy":
  {"protected_branches": true, "custom_branch_policies": false}}
JSON

# Accept: no reviewers. The comment author's association is the authorization.
gh api -X PUT "repos/$REPO/environments/benchmark-accept" --input - <<'JSON'
{"deployment_branch_policy":
  {"protected_branches": true, "custom_branch_policies": false}}
JSON
```

`gh api` nested `key[subkey]=value` cannot express an array of objects, so both
environments use a JSON body. `benchmark-accept` has no required reviewers: the
environment is the secret boundary, and authorization is the comment author's
association (`OWNER`, `MEMBER` or `COLLABORATOR`) plus the protected-branch
review policy. Dropping the approval wait keeps the accept flow from leaving a
red check pending on a human.

## 2. Secrets

The token needs **Workers R2 Storage: Edit** on the bucket. The account id is the
Cloudflare account that owns `read-later-dev`.

```bash
gh secret set CLOUDFLARE_API_TOKEN --env benchmark-write --repo "$REPO"
gh secret set CLOUDFLARE_ACCOUNT_ID --env benchmark-write --repo "$REPO"
gh secret set CLOUDFLARE_API_TOKEN --env benchmark-accept --repo "$REPO"
gh secret set CLOUDFLARE_ACCOUNT_ID --env benchmark-accept --repo "$REPO"
```

Check the boundary: `benchmark-telemetry.yml` has `permissions: contents: read` and does
not reference either secret. If a `pull_request` run can print
`${{ secrets.CLOUDFLARE_API_TOKEN }}` as non-empty, the environment setup is
wrong.

## 3. Lifecycle rule

Expire only the record prefix. `latest.json` and `schema.json` are outside it.

```bash
npx wrangler@4 r2 bucket lifecycle add read-later-dev \
  expire-benchmark-records benchmarks/v1/records/ \
  --expire-days 180 --force
npx wrangler@4 r2 bucket lifecycle list read-later-dev
```

## 4. Seed five records

Run five dispatches on `main`, sequentially. The benchmark workflow cancels an
older run on the same ref, so do not fire them in parallel. Wait for the
measurement to finish, then let `benchmark-baseline` write.

```bash
for i in 1 2 3 4 5; do
  before=$(gh run list --workflow benchmark-telemetry.yml --event workflow_dispatch \
    --branch main --limit 1 --repo "$REPO" \
    --json databaseId --jq '.[0].databaseId')
  gh workflow run benchmark-telemetry.yml --ref main --repo "$REPO"
  for _ in $(seq 1 30); do
    run=$(gh run list --workflow benchmark-telemetry.yml --event workflow_dispatch \
      --branch main --limit 1 --repo "$REPO" \
      --json databaseId --jq '.[0].databaseId')
    [ "$run" != "$before" ] && break
    sleep 2
  done
  gh run watch "$run" --repo "$REPO" --exit-status
  sleep 10   # let the workflow_run baseline job finish
done
```

Confirm the rolling window and the median. With `CORPUS` of four articles and ten
stage arms, five records produce 40 history rows and `runs` of 5:

```bash
BASE=https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev/benchmarks/v1
curl -fsS "$BASE/latest.json" |
  jq '{status, runs: .baseline["004-averages"].extract.runs, rows: (.history | length)}'
curl -fsS "$BASE/schema.json" | jq '.stage.arms, .event.environment_allowlist'
```

Use the observed spread to confirm or adjust the floor and factor in
`compare::threshold` before turning the check on for everyone. Do not change the
sample counts during seeding.

## 5. Enforcement drill

This drill describes the retired pull-request path. It cannot run while the
workflow is dispatch-only; #130 deletes the drill with the acceptance path.

1. On a pull request, make a stage change that clearly exceeds the limit.
2. The `benchmark` check turns red; the summary names the row.
3. From an owner, member or collaborator account, comment
   `/benchmark accept <reason>`.
4. The job writes `records/accepted/<sha>.json`, comments the outcome, and
   reruns the `benchmark` run. The head SHA is pinned before the write; if a
   commit lands while the job runs, it aborts instead of accepting a SHA nobody
   reviewed.
5. The rerun reads the acceptance, reports `accepted`, and the check is green.
6. Push one new commit. It has a new SHA, finds no acceptance, and is judged on
   its own numbers.

From an outside contributor account, step 3 must produce a comment that says
nothing was written and no deployment.

## 6. Forced pointer move

The normal writer installs only a clean measurement. To install one existing run
for a reviewed head, dispatch `benchmark-baseline.yml` from `main`:

```bash
gh workflow run benchmark-baseline.yml --ref main --repo "$REPO" \
  -f run_id=<benchmark run id> \
  -f head_sha=<40-char commit sha> \
  -f reason='<why the pointer must move>' \
  -f force=true
```

The job refuses unless `force` is true, the run is a successful `benchmark` run
for that head, and the head is an ancestor of `main`. It checks out `main`,
builds the judge from `main`, and re-judges the run against the current pointer.
It writes three objects:

- `records/main/<sha>.json`, only if absent. A record for the same head from a
  different run is never overwritten.
- `records/overrides/<sha>.json`, the audit sidecar. It records `run_id`,
  `run_url`, `head_sha`, `reason`, `actor`, `recorded_at` and the re-judged
  `status`. The first sidecar wins; a second forced move for the same head is
  refused.
- `latest.json`, last. It names the sidecar in `override`, and it keeps the
  `recorded_at` monotonic rule, so a forced dispatch cannot move the pointer
  backwards.

`verify` rejects a pointer that names an override without a matching sidecar.
The run summary names the reviewed run, actor, reason, status and both writes,
so the trail is visible without reading R2.

Drill:

1. Dispatch for a head whose benchmark run was `unstable` or `insufficient`.
2. Confirm the summary names the forced move and links the run.
3. Fetch `latest.json` and `records/overrides/<sha>.json`; the pointer's
   `override` key matches the sidecar's `head_sha`.
4. Dispatch again for the same head. It fails before any R2 write.

## 7. Failure shapes

| Shape | Meaning | Action |
|---|---|---|
| `bootstrap` on a pull request | no `latest.json` yet | run the seed loop |
| baseline job says "no pointer written" | measurement was unstable or short | inspect the run; do not retry blindly |
| baseline job says "cannot read the pointer: HTTP …" | CDN or credentials failed; it is not a bootstrap | fix access and rerun; never seed on this |
| baseline job says "pointer is already at or past" | a delayed run arrived after a newer one | expected; nothing to do |
| `record already present` | rerun of a recorded SHA | expected; the first record stands |
| forced job says "an override already exists" | a forced move already recorded this head | the first audit stands; pick another head for a new review |
| forced job says "a main record already exists … from another run" | the head has a record from a different run | use that record's run id, or force another head |
| forced job says "not an ancestor of main" | the head is off `main` or not fetched | pick a head that `main` contains |
| forced job says "pointer is already at or past" | the reviewed run is older than the current pointer | expected; the monotonic rule holds |
| `warn` with "measurement context changed" | runner or config differs; the rows were still compared | read the note; a clean run needs no action |
| workflow warning "stage and app jobs disagree on runner" | GitHub rotated the macOS image between the split jobs | the record uses the stage values and still compares; re-run if you need one image for the whole run |
| `rebaseline` with "no gating series overlapped" | every series is new or removed | comment `/benchmark accept <reason>`, or land a record run that adopts the new set |
| accept says "rerun failed" | the Actions API refused the rerun | push a commit, or rerun the gate by hand |
| accept says "no completed benchmark run" | the gate has not finished or a new commit moved the head | wait, or re-run the gate |
| accept says "the head moved" | a commit landed while the acceptance ran | comment again on the new head |
| schema out of date | tool changed on `main` | the next baseline run republishes it |
