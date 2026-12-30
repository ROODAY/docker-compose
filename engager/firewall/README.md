# engager firewall

Stops containers on the `public` Docker network (Traefik, Plex, LibreSpeed and
the Plex helpers) from opening connections to this host, the LAN, the other
Docker networks or the tailnet, so a compromised public app cannot reach SSH,
Proxmox, Samba or the router. They can still reach the internet and each
other, and answer connections that come in to them.

| Traffic | Goes through | Chain |
|---|---|---|
| to other machines and Docker networks | `DOCKER-USER` | `PUBLIC-FWD` |
| to the host itself | `INPUT` | `PUBLIC-IN` |

On the host, only 80, 443 and 32400 stay open to them: those are public
anyway, and Plex advertises its LAN address. The rules match the bridge name
`br-public`, set in `network-infra.yaml`.

Not covered: ErsatzTV and Tautulli are on `private` as well, and `private` has
no rules, because `traefik-ts` and SSH over Tailscale use it.

## Install

The deploy timer does not install this. After `br-public` exists:

```bash
sudo bash engager/firewall/public-firewall.sh try   # removes itself after 10 min
bash engager/firewall/test.sh
sudo public-firewall keep                           # applies at every boot
```

After changing the script, run the same steps again. `sudo public-firewall
status` shows the rules and how often each matched, and `sudo public-firewall
uninstall` removes everything.

## Adding an app

A public app that needs something on the LAN needs a `RETURN` rule in
`apply()`, above the `REJECT` rules. DNS works because the host uses 1.1.1.1;
if it is ever pointed at the router, allow port 53 to it first.
