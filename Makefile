# Shared Caddy reverse proxy on Docker.
#
#   make init EMAIL=you@example.com          # create .env + data dirs
#   make up                                  # start Caddy
#   make site NAME=myapp FILE=/abs/site.caddy   # add or update a site
#
# Run `make` or `make help` for the full list.

-include .env

CADDY_IMAGE ?= caddy:2-alpine
COMPOSE := docker compose
TS      := $(shell date +%F-%H%M%S)
RUNNING  = docker ps -q -f 'name=^caddy$$' -f status=running | grep -q .
TAR      = docker run --rm -i --entrypoint tar -v "$(CURDIR):/repo" -w /repo $(CADDY_IMAGE)

# `make -C` from another project must not bring its compose settings along.
unexport COMPOSE_FILE COMPOSE_PROJECT_NAME COMPOSE_PROFILES COMPOSE_ENV_FILES

.DEFAULT_GOAL := help
.PHONY: help init up down restart pull update ps logs site rm-site sites \
        validate reload backup restore _check-env _check-ports _check-running

help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' Makefile | \
	  awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------- setup

init: ## Create .env and data dirs: make init EMAIL=you@example.com
	@if [ -f .env ]; then \
	  echo ".env already exists, not touching it"; \
	else \
	  sed "s|<your_email_here>|$(or $(EMAIL),<your_email_here>)|" .env.example > .env && \
	  chmod 600 .env && echo "Created .env"; \
	fi
	@mkdir -p data/data data/config certs backups

# ---------------------------------------------------------------- lifecycle

up: _check-env _check-ports validate ## Start Caddy (also applies .env changes)
	$(COMPOSE) up -d --wait

down: ## Stop and remove the container (sites and certificates are kept)
	$(COMPOSE) down

restart: validate ## Restart the container
	$(COMPOSE) restart

pull: ## Pull the latest image
	$(COMPOSE) pull

update: pull up reload ## Pull latest image, recreate, apply base config changes

ps: ## Show container status
	$(COMPOSE) ps

logs: ## Tail logs
	$(COMPOSE) logs -f --tail=100

# ---------------------------------------------------------------- sites

site: _check-env ## Add or update a site: make site NAME=myapp FILE=/abs/site.caddy
	@./scripts/site.sh add "$(NAME)" "$(FILE)"

rm-site: _check-env ## Remove a site: make rm-site NAME=myapp
	@./scripts/site.sh rm "$(NAME)"

sites: ## List installed sites
	@for f in conf/sites/*.caddy; do [ ! -e "$$f" ] || basename "$$f" .caddy; done

validate: _check-env ## Check the current config
	@out=$$($(COMPOSE) run --rm --no-deps -T caddy caddy validate --config /etc/caddy/Caddyfile </dev/null 2>&1) \
	  && echo "Config is valid" || { echo "$$out" >&2; exit 1; }

reload: _check-running validate ## Apply config and certs/ changes without downtime
	@docker exec caddy caddy reload --force --config /etc/caddy/Caddyfile

# ---------------------------------------------------------------- data

backup: _check-env ## Archive .env, sites and certificates to backups/ (contains private keys)
	@mkdir -p backups data certs
	@umask 077; f=backups/caddy-$(TS).tar.gz; \
	  $(TAR) -czf - .env conf/sites data certs > $$f || { rm -f $$f; exit 1; }; \
	  echo "Saved $$f (contains private keys, keep it safe)"

restore: ## Restore a backup: make restore FILE=backups/caddy-....tar.gz
	@[ -f "$(FILE)" ] || { echo "Usage: make restore FILE=backups/caddy-YYYY-MM-DD-HHMMSS.tar.gz"; exit 1; }
	@tar -tzf "$(FILE)" | grep -q '^conf/sites/' || { echo "$(FILE) is not a Caddy backup"; exit 1; }
	@docker rm -f caddy >/dev/null 2>&1 || true
	@old=backups/pre-restore-$(TS); mkdir -p $$old/sites && chmod 700 $$old && \
	  for p in .env data certs; do [ ! -e $$p ] || mv $$p $$old/ || exit 1; done; \
	  for p in conf/sites/*.caddy; do [ ! -e "$$p" ] || mv "$$p" $$old/sites/ || exit 1; done; \
	  echo "Old state kept in $$old"
	$(TAR) -xzf - < "$(FILE)"
	@$(MAKE) --no-print-directory up

# ---------------------------------------------------------------- guards

_check-env:
	@[ -f .env ] || { echo "Missing .env, run: make init EMAIL=you@example.com"; exit 1; }
	@! grep -q '<your_email_here>' .env || { echo "Set ACME_EMAIL in .env"; exit 1; }

# Linux only: on macOS the container uses the Docker VM's network.
_check-ports:
	@if ! $(RUNNING) && command -v ss >/dev/null 2>&1; then \
	  used=$$(ss -Hltn '( sport = :80 or sport = :443 )'); \
	  if [ -n "$$used" ]; then \
	    echo "Port 80 or 443 is already in use (nginx?):"; echo "$$used"; \
	    echo "See who: sudo ss -ltnp"; exit 1; \
	  fi; \
	fi

_check-running:
	@$(RUNNING) || { echo "Caddy is not running. Start it: make up"; exit 1; }
