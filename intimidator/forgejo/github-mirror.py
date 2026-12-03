"""Keep a Forgejo pull mirror of every GitHub repo the token can see.

Runs as the forgejo-mirror container: one pass, then sleep SYNC_INTERVAL, forever.
Each pass lists every repo the GitHub user owns, collaborates on, or can reach
as an org member, and creates a mirror for any that has none yet. Repos keep
their GitHub path: the user's own go under the Forgejo token's user, and every
other owner (org or person) gets a private Forgejo org of the same name, created
if missing. Owners in EXCLUDE_OWNERS are skipped.

Forgejo itself keeps existing mirrors in sync ([mirror] DEFAULT_INTERVAL), so
this only adds new ones. Mirrors of repos deleted, renamed, or no longer
shared on GitHub are left in place; that is the point of a backup. Remove those
in the Forgejo UI if unwanted.

Environment (set from intimidator/.env; see forgejo/README.md):
  GITHUB_TOKEN     classic GitHub token with the repo scope; Forgejo also stores
                   it in each new mirror to fetch private repos
  FORGEJO_TOKEN    Forgejo token with write:repository, write:organization and
                   read:user
  EXCLUDE_OWNERS   comma-separated GitHub owners to skip (case-insensitive)
  FORGEJO_URL      default http://forgejo:3000
  SYNC_INTERVAL    seconds between passes, default 21600 (6 h)
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

FORGEJO_URL = os.environ.get("FORGEJO_URL", "http://forgejo:3000").rstrip("/")
INTERVAL = int(os.environ.get("SYNC_INTERVAL", "21600"))
EXCLUDE_OWNERS = {o.strip().lower() for o in os.environ.get("EXCLUDE_OWNERS", "").split(",") if o.strip()}


def log(msg):
    print(msg, flush=True)


def request(method, url, token, body=None, timeout=60):
    """Return (status, parsed JSON or None, headers). HTTP errors are returned, not raised."""
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"token {token}")
    req.add_header("Accept", "application/json")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None), resp.headers
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            payload = json.loads(raw) if raw else None
        except ValueError:
            payload = raw.decode(errors="replace")
        return e.code, payload, e.headers


def next_link(headers):
    for part in (headers.get("Link") or "").split(","):
        url, _, rel = part.partition(";")
        if 'rel="next"' in rel:
            return url.strip().strip("<>")
    return None


def github_list(url, token):
    items = []
    while url:
        status, page, headers = request("GET", url, token)
        if status != 200:
            raise RuntimeError(f"GitHub {url}: HTTP {status}: {page}")
        items.extend(page)
        url = next_link(headers)
    return items


def github_repos(token):
    """Every repo the token's user owns, collaborates on, or reaches through an org."""
    return github_list(
        "https://api.github.com/user/repos?affiliation=owner,collaborator,organization_member&per_page=100",
        token,
    )


def ensure_forgejo_org(org, fj_token):
    """True if the Forgejo org exists or was created."""
    status, _, _ = request("GET", f"{FORGEJO_URL}/api/v1/orgs/{urllib.parse.quote(org)}", fj_token)
    if status == 200:
        return True
    if status != 404:
        log(f"skip org {org}: Forgejo lookup HTTP {status}")
        return False
    status, result, _ = request(
        "POST",
        f"{FORGEJO_URL}/api/v1/orgs",
        fj_token,
        {"username": org, "visibility": "private", "description": f"Mirror of github.com/{org}"},
    )
    if status == 201:
        log(f"created Forgejo org {org}")
        return True
    log(f"skip org {org}: could not create it in Forgejo: HTTP {status}: {result}")
    return False


def mirror_repos(repos, owner, gh_token, fj_token):
    """Mirror each repo under the Forgejo user or org `owner`. Returns (created, failed)."""
    created = failed = 0
    for repo in repos:
        name = repo["name"]
        status, existing, _ = request("GET", f"{FORGEJO_URL}/api/v1/repos/{owner}/{name}", fj_token)
        if status == 200:
            if not existing.get("mirror"):
                log(f"skip {name}: {owner}/{name} exists in Forgejo and is not a mirror")
            continue
        if status != 404:
            log(f"skip {name}: Forgejo lookup HTTP {status}: {existing}")
            failed += 1
            continue

        # Large repos clone inside this request, so allow it a long time.
        status, result, _ = request(
            "POST",
            f"{FORGEJO_URL}/api/v1/repos/migrate",
            fj_token,
            {
                "clone_addr": repo["clone_url"],
                "auth_token": gh_token,
                "service": "github",
                "mirror": True,
                "repo_owner": owner,
                "repo_name": name,
                "private": repo["private"],
                "description": repo.get("description") or "",
                "wiki": bool(repo.get("has_wiki")),
                "lfs": True,
            },
            timeout=1800,
        )
        if status == 201:
            log(f"mirrored {repo['full_name']} ({'private' if repo['private'] else 'public'})")
            created += 1
        else:
            log(f"FAILED {repo['full_name']}: HTTP {status}: {result}")
            failed += 1
    return created, failed


def sync_once(gh_token, fj_token):
    status, me, _ = request("GET", f"{FORGEJO_URL}/api/v1/user", fj_token)
    if status != 200:
        raise RuntimeError(f"Forgejo /user: HTTP {status}: {me}")
    status, gh_me, _ = request("GET", "https://api.github.com/user", gh_token)
    if status != 200:
        raise RuntimeError(f"GitHub /user: HTTP {status}: {gh_me}")

    by_owner = {}
    for repo in github_repos(gh_token):
        by_owner.setdefault(repo["owner"]["login"], []).append(repo)

    total = created = failed = skipped = 0
    for gh_owner in sorted(by_owner, key=str.lower):
        repos = by_owner[gh_owner]
        if gh_owner.lower() in EXCLUDE_OWNERS:
            skipped += len(repos)
            continue
        if gh_owner.lower() == gh_me["login"].lower():
            owner = me["login"]
        elif ensure_forgejo_org(gh_owner, fj_token):
            owner = gh_owner
        else:
            failed += len(repos)
            continue
        c, f = mirror_repos(repos, owner, gh_token, fj_token)
        total += len(repos)
        created += c
        failed += f

    log(f"pass done: {total} GitHub repos from {len(by_owner)} owners "
        f"({skipped} excluded), {created} new mirrors, {failed} failures")


def main():
    gh_token = os.environ.get("GITHUB_TOKEN", "").strip()
    fj_token = os.environ.get("FORGEJO_TOKEN", "").strip()
    if not gh_token or not fj_token:
        # Idle instead of exiting, so the deploy does not flag a dead container
        # before the tokens exist (they need Forgejo to be up first).
        log("GITHUB_TOKEN or FORGEJO_TOKEN not set; idling. Set FORGEJO_MIRROR_GITHUB_TOKEN "
            "and FORGEJO_MIRROR_FORGEJO_TOKEN in intimidator/.env, then recreate this container.")
        while True:
            time.sleep(86400)

    while True:
        try:
            sync_once(gh_token, fj_token)
        except Exception as e:  # keep the loop alive across network blips
            log(f"pass failed: {e}")
        time.sleep(INTERVAL)


if __name__ == "__main__":
    sys.exit(main())
