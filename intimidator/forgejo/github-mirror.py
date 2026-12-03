"""Keep a Forgejo pull mirror of every GitHub repo the token's user owns.

Runs as the forgejo-mirror container: one pass, then sleep SYNC_INTERVAL, forever.
Each pass creates a mirror for any owned GitHub repo that has none yet. Forgejo
itself keeps existing mirrors in sync ([mirror] DEFAULT_INTERVAL), so this only
adds new ones. Mirrors of repos deleted or renamed on GitHub are left in place;
that is the point of a backup. Remove those in the Forgejo UI if unwanted.

Environment (set from intimidator/.env; see forgejo/README.md):
  GITHUB_TOKEN    read-only GitHub token; Forgejo also stores it in each mirror
                  to fetch private repos
  FORGEJO_TOKEN   Forgejo token with write:repository and read:user
  FORGEJO_URL     default http://forgejo:3000
  SYNC_INTERVAL   seconds between passes, default 21600 (6 h)
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

FORGEJO_URL = os.environ.get("FORGEJO_URL", "http://forgejo:3000").rstrip("/")
INTERVAL = int(os.environ.get("SYNC_INTERVAL", "21600"))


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


def github_repos(token):
    url = "https://api.github.com/user/repos?affiliation=owner&per_page=100"
    repos = []
    while url:
        status, page, headers = request("GET", url, token)
        if status != 200:
            raise RuntimeError(f"GitHub repo list: HTTP {status}: {page}")
        repos.extend(page)
        url = next_link(headers)
    return repos


def sync_once(gh_token, fj_token):
    status, me, _ = request("GET", f"{FORGEJO_URL}/api/v1/user", fj_token)
    if status != 200:
        raise RuntimeError(f"Forgejo /user: HTTP {status}: {me}")
    owner = me["login"]

    repos = github_repos(gh_token)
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

    log(f"pass done: {len(repos)} GitHub repos, {created} new mirrors, {failed} failures")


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
