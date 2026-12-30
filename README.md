# Caddy Docker

One [Caddy](https://caddyserver.com) reverse proxy per server, with automatic
HTTPS. Each project keeps its routes in its own repo and applies them on
deploy. This repo holds no project-specific config, so it can be cloned onto
any server.

## Quick Start

Needs a Linux server with Docker Compose v2, `make` and `bash`. Open ports 80/tcp,
443/tcp and 443/udp.

```bash
make init EMAIL=you@example.com   # creates .env + data dirs
make up                           # starts with zero sites
```

## Add a Project

**1.** Add `docker/site.caddy` to the project:

```caddy
example.com {
	import app 127.0.0.1:3000
}
```

`import app` is a `reverse_proxy` shortcut defined in
[conf/Caddyfile](conf/Caddyfile). It sets safe client IP headers. More in
[examples/](examples/).

**2.** Publish the app on loopback only, with a port unique on that server:

```yaml
ports:
  - "127.0.0.1:3000:3000"
```

**3.** Call this repo from the project's Makefile, after the app is up:

```make
CADDY_DIR ?= ../caddy

deploy:
	git pull --ff-only
	docker compose up -d --build --wait
	$(MAKE) -C $(CADDY_DIR) site NAME=myapp FILE=$(CURDIR)/docker/site.caddy
```

Every deploy now applies route changes. `make site`:

- validates the complete config first; if it is invalid, the deploy fails and
  nothing changes
- rejects a domain that another project already uses
- reloads without downtime, and restores the old file if the reload fails
- is safe to run from parallel deploys
- saves the file and warns if Caddy is not running

## Make Targets

| Target | What it does |
| --- | --- |
| `make init EMAIL=...` | Create `.env` and data dirs |
| `make up` / `make down` | Start (also applies `.env` changes) / stop |
| `make restart` | Restart the container |
| `make update` | Pull latest image, recreate, reload |
| `make ps` / `make logs` | Status / tail logs |
| `make site NAME=... FILE=...` | Add or update a site (absolute path) |
| `make rm-site NAME=...` | Remove a site |
| `make sites` | List installed sites |
| `make validate` / `make reload` | Check / apply the current config |
| `make backup` / `make restore FILE=...` | Archive / restore `.env`, sites, certificates |

After `git pull` in this repo, run `make reload`, or `make up` if
`docker-compose.yml` changed.

## Configuration

`.env`:

| Variable | Default | Purpose |
| --- | --- | --- |
| `ACME_EMAIL` | (required) | Contact for certificate issuance |
| `PROXY_MODE` | `direct` | `direct`, `cloudflare` or `cloudfront` |
| `HEALTH_PORT` | `2020` | Loopback-only health endpoint |
| `CADDY_IMAGE` | `caddy:2-alpine` | Image override |

### Cloudflare

For proxied (orange cloud) domains, set `PROXY_MODE=cloudflare` and run
`make up`. Apps then see the visitor's IP instead of Cloudflare's. Domains
pointing straight at the server keep working.

- Set SSL/TLS mode to **Full (strict)**. **Flexible** causes a redirect loop.
- If certificate issuance fails behind the proxy, create an Origin CA
  certificate in Cloudflare, put it in `certs/`, and use
  [examples/origin-cert.caddy](examples/origin-cert.caddy). Run `make reload`
  after replacing a certificate.
- Cloudflare's ranges are in
  [conf/proxy/cloudflare.caddy](conf/proxy/cloudflare.caddy). Compare with
  <https://www.cloudflare.com/ips/> now and then.

### CloudFront

For domains behind Amazon CloudFront, set `PROXY_MODE=cloudfront` and run
`make up`. Apps then see the visitor's IP instead of CloudFront's. Domains
pointing straight at the server keep working.

- Forward the `Host` header to the origin, and set the origin protocol to
  **HTTPS only**.
- For certificates, only the HTTP challenge works, because CloudFront ends TLS.
  Add a behavior for `/.well-known/acme-challenge/*` that allows HTTP from
  viewers, has caching off, forwards `Host`, and uses an origin with protocol
  **HTTP only**. Without it, the redirect to HTTPS reaches a server that has no
  certificate yet.
- Optional, per site: skip the challenge that cannot succeed.

  ```caddy
  tls {
  	issuer acme {
  		disable_tlsalpn_challenge
  	}
  }
  ```

- AWS changes its ranges now and then. Refresh them with the command in
  [conf/proxy/cloudfront.caddy](conf/proxy/cloudfront.caddy), then run
  `make reload`.

## Moving from nginx

| nginx | Caddy |
| --- | --- |
| `server_name a.com;` | `a.com { ... }` |
| `proxy_pass http://127.0.0.1:3000;` | `import app 127.0.0.1:3000` |
| `location /v1/ { proxy_pass ...; }` | `import app /v1/* 127.0.0.1:3001` |
| `location /x/ { return 404; }` | `respond /x/* 404` |
| `client_max_body_size 25m;` | `request_body { max_size 25MB }` (on separate lines) |
| `proxy_set_header`, WebSocket `Upgrade`, certbot | Built in |

nginx and Caddy both need ports 80 and 443, so switch a whole server at once:

```bash
make init EMAIL=you@example.com
make site NAME=... FILE=...          # repeat for every site; saved, not live yet
make validate
sudo systemctl disable --now nginx
make up
```

Certificates are issued on first start, so HTTPS can take a few seconds per
domain. To roll back: `make down && sudo systemctl enable --now nginx`.

Also remove any nginx step from the projects' deploys.

## Moving a Site to Another Server

1. Deploy the project on the new server.
2. Point DNS to it.
3. On the old server: `make rm-site NAME=...`

## Good to Know

- **Docker-published ports bypass `ufw`.** `"3000:3000"` exposes the app
  publicly, around Caddy. Always use `"127.0.0.1:3000:3000"`.
- **Site files are trusted.** Anyone who can deploy a project can change
  routing on that server.
- **Certificates live in `data/`.** Don't delete it: Let's Encrypt limits how
  often certificates can be reissued.
- **Backups contain private keys.** `make restore` moves the current state to
  `backups/pre-restore-<timestamp>` first.
- **macOS:** works for testing, but enable host networking in Docker Desktop
  to reach sites from the Mac itself.

## License

[MIT](LICENSE)
