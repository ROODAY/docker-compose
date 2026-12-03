# Forgejo (GitHub mirror)

A tailnet-only copy of every GitHub repo, with a web UI, at
https://forgejo.intimidator.ts.rooday.com. It's defined in `../forgejo.yaml`.

- **forgejo** keeps a pull mirror of each repo. Each mirror fetches from GitHub every 4 hours
  (`FORGEJO__mirror__DEFAULT_INTERVAL`). Only git data and the wiki are synced:
  issues, PRs and releases aren't mirrored.
- **forgejo-mirror** runs `github-mirror.py` every 6 hours. It creates a mirror for
  any GitHub repo you own that has none yet. If a repo is deleted or renamed on GitHub,
  its mirror is kept.
- **Data:** everything (repos, SQLite database, `app.ini`) is in the ZFS dataset
  `tank/forgejo` at `/mnt/tank/forgejo`. Duplicacy already backs up `/mnt/tank`
  to B2. Duplicacy copies the database while Forgejo is running, so in a restore
  the git repos are what you can count on. The database can be rebuilt by
  mirroring again.

## Setup

### 1. Create the dataset before the first deploy

If you skip this, Docker creates a root-owned plain directory, and Forgejo
exits with `/var/lib/gitea/git is not writable`.

```bash
sudo zfs create tank/forgejo
zfs get -H -o value mountpoint tank/forgejo   # expect /mnt/tank/forgejo
sudo chown 1000:1000 /mnt/tank/forgejo
```

### 2. Deploy, then create the admin user

After the PR merges, either let the timer deploy it or run
`bash ./intimidator/update-now.sh`. There is no install wizard (`INSTALL_LOCK=true`)
and sign-ups are off, so create the admin user from the CLI:

```bash
docker exec forgejo forgejo admin user create --admin \
  --username rooday --email <your email> --random-password
```

Log in with the printed password. Forgejo then asks you to set a new one.

### 3. Tokens for the mirror job

- **GitHub:** create a fine-grained token with these settings:
  - Repository access: *All repositories*.
  - Permissions: *Contents: Read-only* (*Metadata* is added automatically).
  - Expiration: none, if your account allows it.

  Each mirror stores the token it was created with. If that token expires,
  private repos stop syncing until you update the token under each repo's
  *Settings → Mirror settings*.
- **Forgejo:**
  ```bash
  docker exec forgejo forgejo admin user generate-access-token \
    --username rooday --token-name github-mirror \
    --scopes write:repository,read:user --raw
  ```

Add both to `intimidator/.env`:

```
FORGEJO_MIRROR_GITHUB_TOKEN=github_pat_...
FORGEJO_MIRROR_FORGEJO_TOKEN=...
```

Then recreate the job and watch the first pass:

```bash
cd ~/docker-compose/intimidator
docker compose up -d forgejo-mirror
docker logs -f forgejo-mirror
```

Without the tokens, the job only logs that they're missing and waits, so deploys
work before this step. The first pass clones every repo, so expect it to take a
while.

### 4. Uptime Kuma

Add an HTTP monitor for `https://forgejo.intimidator.ts.rooday.com/api/healthz`.

## Day to day

- **Sync a repo now:** open the repo, go to *Settings → Mirror settings* and click
  *Synchronize now*.
- **Run the new-repo check now:** `docker restart forgejo-mirror`.
- **Deleting a mirror in Forgejo:** the next pass recreates it while the repo
  still exists on GitHub.
