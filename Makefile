# =============================================================================
# Vexa open-core — top-level deploy entrypoint (Docker Compose)
# =============================================================================
.PHONY: all up dev down token doctor bot lite probe bank-profile login help

SURFACE ?= compose

help:
	@echo "Vexa deploy:"
	@echo "  make up    turnkey: seed .env, build + start the stack from this checkout, wait /health"
	@echo "  make token provision an API token (prints the key once)"
	@echo "  make doctor health: services, gateway, transcription reachability, token auth"
	@echo "  make all   full stack from the PUBLISHED images (release path)"
	@echo "  make dev   full stack built from THIS checkout, tagged :dev (contributors)"
	@echo "  make bot   build the meeting bot from source into vexa/vexa-bot:dev (dev path)"
	@echo "  make lite  single-container Vexa Lite from the published image"
	@echo "  make probe full-journey smoke probe of a RUNNING install (SURFACE=compose|lite|helm)"
	@echo "  make bank-profile the restricted reference environment, a release gate (IMAGE_TAG=<tag>; bbb-sized)"
	@echo "  make login provision an authenticated-bot session (sign in once; uploads to userdata storage)"
	@echo "  make down  stop the compose stack"

all:                  ## full compose stack from the PUBLISHED images (x86 release path)
	@$(MAKE) --no-print-directory -C deploy/compose up

# --- turnkey (fork): clone → `make up` → running ------------------------------
# Builds from THIS checkout (IMAGE_TAG=dev) instead of pulling published images:
# the published bot has no linux/arm64 image and vexaai/vexa-bot:dev on the hub is
# the old 0.10 line, so build-from-checkout is the only path that works on every
# host this fork targets. Seeds deploy/compose/.env via mint-dev-env.sh (the repo's
# own seeder — mints every secret, never overwrites a value already set), waits for
# the gateway /health, then prints the URL and the next step.
up:
	@$(MAKE) --no-print-directory -C deploy/compose _preflight
	@if [ ! -f deploy/compose/.env ]; then \
		./deploy/compose/mint-dev-env.sh deploy/compose/.env; \
		sed -i -e 's|^IMAGE_TAG=.*|IMAGE_TAG=dev|' \
		       -e 's|^BROWSER_IMAGE=.*|BROWSER_IMAGE=vexa/vexa-bot:dev|' deploy/compose/.env; \
		echo "→ seeded deploy/compose/.env (fork defaults: IMAGE_TAG=dev, local bot image)"; \
	fi
	@$(MAKE) --no-print-directory -C deploy/compose dev
	@if _bi=$$(sed -n 's/^BROWSER_IMAGE=//p' deploy/compose/.env | head -1); \
		! docker image inspect "$$_bi" >/dev/null 2>&1; then \
		echo "→ building the meeting bot from this checkout ($$_bi) — one-time, several GB"; \
		$(MAKE) --no-print-directory -C deploy/compose bot \
		|| echo "⚠ bot build failed — stack is up; bots cannot join until this succeeds: make -C deploy/compose bot"; \
	fi
	@GW=$$(sed -n 's/^API_GATEWAY_HOST_PORT=//p' deploy/compose/.env | head -1); GW=$${GW:-18056}; \
	ok=""; for i in $$(seq 1 60); do \
		curl -fsS "http://127.0.0.1:$$GW/health" >/dev/null 2>&1 && ok=1 && break; sleep 2; done; \
	if [ -n "$$ok" ]; then \
		echo ""; \
		echo "═══════════════════════════════════════════════════════════"; \
		echo "  Vexa is up (built from this checkout, IMAGE_TAG=dev)."; \
		echo "    API gateway : http://localhost:$$GW  (/health OK)"; \
		echo "  Next: make token   ← mint your API key (X-API-Key), then:"; \
		echo "    curl -X POST http://localhost:$$GW/bots -H \"X-API-Key: \$\$KEY\" \\"; \
		echo "      -H 'Content-Type: application/json' \\"; \
		echo "      -d '{\"platform\":\"google_meet\",\"native_meeting_id\":\"abc-defg-hij\",\"bot_name\":\"Vexa\"}'"; \
		echo "═══════════════════════════════════════════════════════════"; \
	else \
		echo "✗ gateway /health did not come up on :$$GW — diagnose: make doctor"; exit 1; \
	fi

## token — mint (idempotently) an API token for this deployment; prints ONLY the token.
## Reads ADMIN_TOKEN from deploy/compose/.env (written by `make up`); the admin-api port
## is resolved by deploy/compose's own provision-token target from the same .env.
token:
	@test -f deploy/compose/.env || { echo "no deploy/compose/.env — run: make up"; exit 1; }
	@ATOK=$$(sed -n 's/^ADMIN_TOKEN=//p' deploy/compose/.env | head -1 | sed -E 's/[[:space:]]+#.*//; s/[[:space:]]+$$//'); \
	$(MAKE) --no-print-directory -C deploy/compose provision-token ADMIN_TOKEN="$$ATOK"

## doctor — health of every stack service, gateway /health, transcription (whisper)
## reachability, and a live authenticated API call. Read-only except that, without
## VEXA_TOKEN set, it mints one throwaway check token (idempotent user, additive token).
doctor:
	@./deploy/doctor.sh

lite:                ## single-container Vexa Lite (provision + run + verify) — see deploy/lite
	@$(MAKE) --no-print-directory -C deploy/lite all

dev:                 ## full stack built from this checkout (:dev tags — never shadows published v012)
	@$(MAKE) --no-print-directory -C deploy/compose dev

bot:                 ## build the meeting bot from source → vexa/vexa-bot:dev (dev path; install pulls the published bot)
	@$(MAKE) --no-print-directory -C deploy/compose bot

probe:               ## full-journey smoke probe (spawn→…→stop + log sweep) of a running install — see deploy/$(SURFACE)/probe.sh
	@./deploy/$(SURFACE)/probe.sh

bank-profile:        ## bank-ready gate: kind + Calico + PSA restricted/restricted-v2 + egress allowlist + corp CA + OIDC — see deploy/bank-profile
	@./deploy/bank-profile/run.sh all

login:               ## provision an authenticated-bot session — sign in once, persist it (docs: /authenticated-bots)
	@pnpm --filter @vexa/remote-browser login

down:                ## stop the compose stack
	@$(MAKE) --no-print-directory -C deploy/compose down
