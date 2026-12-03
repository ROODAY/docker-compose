# Forgejo (GitHub mirror)

A tailnet-only copy of every GitHub repo you can read, with a web UI, at
https://forgejo.intimidator.ts.rooday.com. It's defined in `../forgejo.yaml`.

- **forgejo** keeps a pull mirror of each repo. Each mirror fetches from GitHub every 4 hours
  (`FORGEJO__mirror__DEFAULT_INTERVAL`). Only git data and the wiki are synced:
  issues, PRs and releases aren't mirrored.
- **forgejo-mirror** runs `github-mirror.py` every 6 hours. It creates a mirror for
  any GitHub repo the token can read that has none yet: your own, your orgs', and
  ones you collaborate on. Repos keep their GitHub path. Yours go under your
  Forgejo user, and every other owner (org or person) gets a private Forgejo org of
  the same name, created automatically. If a repo is deleted, renamed or no
  longer shared on GitHub, its mirror is kept.
- **Skipped owners:** `EXCLUDE_OWNERS` in `../forgejo.yaml` lists GitHub owners
  not to mirror (EpicGames, MLH, Bostonhacks, campus-experts). Removing an owner
  from the list mirrors its repos on the next pass. Adding one stops new mirrors
  but keeps the existing ones; delete those in Forgejo if unwanted.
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

- **GitHub:** create a classic token (*Settings → Developer settings → Tokens
  (classic)*) with the `repo` scope and no expiration. A fine-grained token
  can't do this job: each one covers a single owner, and none can read private
  repos owned by other people. Classic `repo` has no read-only option, so this
  token can also write. It stays in `.env` and in Forgejo, on the tailnet only.

  Each mirror stores the token it was created with. If that token expires or
  is revoked, its private mirrors stop syncing until you update the token
  under each repo's *Settings → Mirror settings*. (The first 84 `rooday/*`
  mirrors use an older fine-grained read-only token, "forgejo-mirror
  (intimidator)". Keep it on GitHub, or those private repos stop syncing.)
- **Forgejo:**
  ```bash
  docker exec forgejo forgejo admin user generate-access-token \
    --username rooday --token-name github-mirror \
    --scopes write:repository,write:organization,read:user --raw
  ```

Add both to `intimidator/.env`:

```
FORGEJO_MIRROR_GITHUB_TOKEN=ghp_...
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

### 5. Email

Forgejo sends mail (password resets, notifications) through SES, as
`Forgejo <forgejo@mail.rooday.com>`. It uses the same SES SMTP credentials as
duplicacy-util. Put them in `intimidator/.env`:

```
FORGEJO_SMTP_USER=<SES SMTP username>
FORGEJO_SMTP_PASSWORD=<SES SMTP password>
```

Then `docker compose up -d forgejo` and send a test mail from *Site
administration → Configuration → Mailer configuration*. Mail goes to each
user's account address (*Settings → Account*).

## Day to day

- **Sync a repo now:** open the repo, go to *Settings → Mirror settings* and click
  *Synchronize now*.
- **Run the new-repo check now:** `docker restart forgejo-mirror`. Also do this
  after editing `github-mirror.py`, which Compose doesn't watch.
- **Deleting a mirror in Forgejo:** the next pass recreates it while the repo
  still exists on GitHub.
