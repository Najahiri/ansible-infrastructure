# ansible-infrastructure

Ansible setup for a small self-hosted services server on Debian 13. One
playbook turns a fresh Debian server into the full stack: hardened base
system, Apache with Let's Encrypt in front of every site, Docker apps,
Nextcloud, WordPress, a static blog that redeploys on every push, and
Foundry VTT.

**Rebuilt from scratch in about 7 minutes** (fresh Debian 13 VM,
`time ansible-playbook site.yml`: 7m19s). A second run reports `changed=0`.
Restoring the data from backup comes on top.

**Tested on a public server** (a Debian 13 instance at Linode): Let's Encrypt
certificates issued for all seven sites, the smoke test passing with
certificate validation, the blog redeploying on a push to GitHub, and a
second run reporting `changed=0`.

## What it sets up

| Role              | What it does                                                                 |
|-------------------|------------------------------------------------------------------------------|
| `base`            | Debian check, admin user with SSH key and no sudo (root via `su`), key-only SSH, no root login, ufw, fail2ban, unattended upgrades |
| `docker_services` | Docker from the official repo, plus one Compose stack each for SilverBullet, Vaultwarden and Calibre-web, each bound to `127.0.0.1` |
| `apache_vhosts`   | Apache with one vhost per site: reverse proxy (with optional WebSockets) or document root; HTTPS with Let's Encrypt or a self-signed certificate; opens 80/443 in ufw |
| `nextcloud`       | PHP, MariaDB and Nextcloud, installed directly on the host, with a cron job for background tasks |
| `wordpress`       | One folder, database and `wp-config.php` per WordPress site                  |
| `static_sites`    | Clones static sites from Git as a `deployer` user, with per-site deploy keys, and runs a webhook listener that pulls on every push |
| `foundry`         | Node.js from NodeSource, Foundry VTT as a systemd service under its own user |

The last play in `site.yml` is a **smoke test**: from your machine, it
requests every vhost and fails the run if one doesn't answer with `200`, a
redirect or `401`. With real Let's Encrypt certificates it also validates
them, so an expired or wrong certificate fails the run.

## Hosts

The repo contains one host, `services-test`, an Incus VM used to test the
playbook. `group_vars/services/main.yml` holds what every services host
shares, and it matches the production server: the same image tags and release
versions, the same ports and the same data paths under `/srv/dataSSD`. The
test VM is therefore a rehearsal of production, and backups restore into the
same places. `host_vars/<host>/` holds only what differs per host: domain
names, TLS, the vhost list and the secrets.

## Layout

```
ansible.cfg          inventory, vault script, pipelining, force_handlers
inventory.ini        the hosts
requirements.yml     Ansible collections the roles need
site.yml             the roles, then the smoke test
vault-pass.sh        prints the vault password from the file named in .env
.env.example         copy to .env (not in Git)
cloud-init.yaml.example   copy to cloud-init.yaml (not in Git) to bootstrap a VM
group_vars/all/      every host: su, admin user and SSH key
group_vars/services/ shared versions, ports, paths, stacks and sites
host_vars/<host>/    main.yml (names, TLS, vhosts) and vault.yml (secrets)
files/               the Foundry zip (not in Git, needs a license)
roles/               base, docker_services, apache_vhosts, nextcloud,
                     wordpress, static_sites, foundry
```

Each role documents its variables in `roles/<role>/defaults/main.yml`.

## Quick start

**On your machine** (tested with ansible-core 2.19):

```sh
ansible-galaxy collection install -r requirements.yml
cp .env.example .env          # set VAULT_PASSWORD_FILE to a file outside the repo
```

You also need the Foundry Node.js build in `files/` (see `foundry_zip`), and
your machine must resolve the sites' names for the smoke test. For the test
VM, add the `.test` names to `/etc/hosts`.

**A test VM:**

```sh
cp cloud-init.yaml.example cloud-init.yaml
openssl passwd -6             # root password hash for cloud-init.yaml;
                              # use the same password as vault_become_password
incus launch images:debian/13/cloud services-test --vm \
  -c limits.cpu=2 -c limits.memory=4GiB \
  -c cloud-init.user-data="$(cat cloud-init.yaml)"
```

cloud-init creates the admin user with your SSH key and sets root's password.
Put the VM's IP in `inventory.ini`. On a provider without cloud-init support,
do the same by hand: create the admin user, add the key to its
`~/.ssh/authorized_keys`, set root's password and install `python3`.

**Run:**

```sh
ansible-playbook site.yml --limit services-test     # build or update
ansible-playbook site.yml --limit services-test     # again: expect changed=0
```

Use `--limit` as soon as the inventory has more than one host.

## HTTPS

`apache_tls` in the host's `main.yml` picks the mode:

| Mode          | What happens                                                                 |
|---------------|------------------------------------------------------------------------------|
| `none`        | plain HTTP on port 80                                                        |
| `selfsigned`  | HTTPS with Debian's snakeoil certificate; browsers warn (used on the test VM) |
| `letsencrypt` | HTTPS with Let's Encrypt certificates, one per vhost, renewed by Debian's `certbot.timer` |

With `letsencrypt`, a run first sets up port 80 for every site: everything
redirects to HTTPS except `/.well-known/acme-challenge/`, which Apache serves
from a shared webroot. certbot then requests the certificates, and each vhost
gets its HTTPS section once its certificate exists, so Apache never points at
a missing file. Later runs only contact Let's Encrypt when a certificate is
missing, due for renewal, or covers different names.

- The site's names must already point to the server in DNS.
- Start with `apache_letsencrypt_staging: true` (Let's Encrypt's test
  server, no rate limits). Before switching to real certificates, delete the
  staging ones with `certbot delete --cert-name <vhost name>`.
- `apache_letsencrypt_email` is optional. Let's Encrypt no longer sends
  expiry emails, so the role registers without one when it's empty.

## Secrets

Every secret is in `host_vars/<host>/vault.yml`, encrypted with
`ansible-vault`. `group_vars/services/main.yml` maps each role variable to a
vault variable (`nextcloud_db_password: "{{ vault_nextcloud_db_password }}"`),
so you can see where every secret is used without decrypting anything.

Each host's vault must define: `vault_become_password`,
`vault_silverbullet_user`, `vault_silverbullet_password`,
`vault_vaultwarden_admin_token`, `vault_nextcloud_db_password`,
`vault_nextcloud_admin_password`, `vault_wordpress_orlic_db_user`,
`vault_wordpress_orlic_db_password`, `vault_najahiri_deploy_key` and
`vault_najahiri_webhook_secret`.

```sh
ansible-vault edit host_vars/services-test/vault.yml
```

> **Set the passwords before the first run.** The Nextcloud installer and
> `wp-config.php` are written only once. Changing a database password later
> updates MariaDB but not the app's config, and the app loses its database.
> When moving an existing server onto the playbook, its vault must hold the
> passwords already in use.

Tasks that handle secrets hide their output. When one fails, rerun with
`-e hide_secrets=false` to see why.

## Adding a site

A site needs an entry in its role's list and an `apache_vhosts` entry in the
host's `main.yml`:

```yaml
apache_vhosts:
  - name: myapp                       # file name in sites-available, and the certificate's name
    server_name: myapp.example.org
    server_aliases: [myapp.example.ch]          # optional
    proxy_to: "http://127.0.0.1:{{ myapp_port }}/"   # or document_root: /path
    websocket: true                   # optional, with proxy_to
    # allow_override: None            # optional, with document_root
    # proxy_paths:                    # optional: hand single paths to a local service
    #   - path: /hooks/
    #     to: "http://127.0.0.1:{{ static_sites_webhook_port }}/hooks/"

wordpress_sites:
  - name: myblog                      # letters, digits, underscores
    path: /srv/dataSSD/myblog         # optional, default /var/www/<name>
    db_name: myblog                   # optional, default wp_<name>
    db_user: "{{ vault_myblog_db_user }}"       # optional, default wp_<name>
    db_password: "{{ vault_myblog_db_password }}"

static_sites:
  - name: mysite
    repo: git@github.com:me/mysite.git
    dest: /srv/dataSSD/mysite
    deploy_key: true                  # optional; key in static_sites_deploy_keys.mysite
```

Build `proxy_to` from the app's port variable rather than typing the number,
so a port change in `group_vars` moves the vhost with it. Define the port
variables in `group_vars`: the smoke test reads the vhost list without the
roles, so it doesn't see role defaults.

## Static sites and the webhook

Each site is cloned once by the `deployer` user, using its deploy key. For
every site listed in `static_sites_webhook_secrets`, a webhook listener
(Debian's `webhook` package, running as `deployer` on `127.0.0.1`) accepts
`POST /hooks/deploy-<name>`. It runs `git pull --ff-only` in the checkout,
but only if the request is signed with the site's secret
(`X-Hub-Signature-256`) and the push was to the deployed branch. Apache hands
`/hooks/` to the listener through the site's `proxy_paths`.

On GitHub (repo → *Settings → Webhooks*): payload URL
`https://<site>/hooks/deploy-<name>`, content type `application/json`, the
secret from the vault, and only the push event. The site serves its
committed `_site` folder as it is: nothing is built on the server.

To test without GitHub, send the same signed request:

```sh
payload='{"ref":"refs/heads/main"}'
sig=$(printf '%s' "$payload" | openssl dgst -sha256 -hmac "$SECRET" -r | cut -d' ' -f1)
curl -sk https://<site>/hooks/deploy-<name> -H 'Content-Type: application/json' \
  -H "X-Hub-Signature-256: sha256=$sig" -d "$payload"      # "Deploy started"
```

## Checking a run

- **Idempotency:** a second run ends with `changed=0`.
- **Smoke test:** runs at the end of every play. On a fresh host,
  `calibre.test` can answer `502` for a few minutes while the container
  installs Calibre; rerun just the test with `--tags smoke`.
- **Dry run:** `ansible-playbook site.yml --check --diff` works on a host that
  has been set up once. On a fresh host it fails, because check mode doesn't
  add the Docker repository or install MariaDB.
- **By hand**, for example:
  ```sh
  ansible services -b -m command -a "ufw status verbose"
  ansible services -b -m command -a "docker ps"
  ansible services -b -m command -a "certbot certificates"
  ansible services -b -m command -a "journalctl -u webhook-static-sites -n 20 --no-pager"
  ```

## On a public host

Some apps have an open setup screen until someone completes it, and bots
scan for exactly those. Right after the first run on a reachable host:
finish the WordPress installer, give Foundry its license and an admin
password, and change Calibre-web's default `admin` / `admin123` password.
Vaultwarden sign-ups should stay off (`vaultwarden_signups_allowed: false`);
invite users from its `/admin` page instead.

## Updating

- **Docker apps:** change the image tag in `group_vars/services/main.yml` and
  run the playbook. Compose pulls the new image and recreates the container.
- **Nextcloud and WordPress:** use their own updaters, then set
  `nextcloud_version` / `wordpress_version` to match, so a rebuild installs the
  same version. The playbook never upgrades an existing install.
- **Foundry:** put the new zip in `files/`, point `foundry_zip` at it, delete
  `foundry_install_dir` on the server and run the playbook. It unpacks the new
  release and restarts Foundry; the data folder isn't touched.
- **Static sites:** push to the repository; the webhook pulls.
- **Debian packages:** unattended-upgrades installs Debian's updates daily.
  Docker and NodeSource packages are updated by hand.

## Design decisions

- **No sudo; root through `su`.** The admin user logs in with an SSH key and
  has no sudo rights. Ansible becomes root with `su -l` and root's password
  from the vault, so getting root takes both the key and the password. The
  price is speed: `su` can't take its password the way Ansible's pipelining
  needs, so every task uploads its code first. Over the internet, a run that
  changes nothing takes several minutes.
- **`runuser` instead of `become_user`.** With `su`, switching to `www-data`
  or `deployer` would need their passwords. Tasks that must run as them run as
  root and start their command with `runuser -u <user> --`.
- **Docker bypasses ufw.** Ports published by Docker ignore ufw, so every
  container is bound to `127.0.0.1` and only reachable through Apache.
- **Dedicated users per service.** SilverBullet, Calibre-web, Foundry and the
  static sites each run as their own system user. Foundry's program files
  belong to root, so Foundry can't modify its own code (which also means its
  built-in updater doesn't work).
- **Ansible owns its own config files, not the apps'.** Nextcloud settings go
  into a separate `config/ansible.config.php`, and `wp-config.php` is written
  only once, so the apps can manage their own files and runs stay at
  `changed=0`.
- **Certificates through webroot, one per vhost.** certbot only places
  challenge files; it never edits Apache's configuration, which belongs to
  Ansible.
- **Versions are pinned to production.** A rebuild produces what's running
  today, and backups fit. Debian packages aren't pinned, so security updates
  keep flowing.
- **Production settings aren't published.** Only the test VM's `host_vars`
  are in the repo; its vault, with random test passwords, shows the keys a
  host needs.

## Not automated yet

- **Backups and restore:** the playbook rebuilds the configuration; data comes
  back from the existing backups.
- **Debian's own apt sources** are used as the image ships them; only the
  Docker and NodeSource repositories are managed.
- **Pinned extras:** linuxserver's `universal-calibre` mod is downloaded at
  container start and isn't pinned to a version.

## Notes from testing

- On the Linode instance (Frankfurt), pulling images from `ghcr.io` over
  IPv6 was reset mid-download twice; over IPv4 it worked. If image pulls fail
  the same way, disable IPv6 for the run
  (`sysctl -w net.ipv6.conf.all.disable_ipv6=1`) or retry.