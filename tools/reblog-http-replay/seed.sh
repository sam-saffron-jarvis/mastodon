#!/usr/bin/env bash
# Only the v2 Unix-only launcher may run this schema/seed preparation.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
[[ ${DB_USER:-} == mqv2_fixture_app && ${DB_HOST:-} == "${V2_FIXTURE_DIR:?}/pg" &&
   ${DB_NAME:-} == "${V2_DB_ACTUAL:?}" && $DB_NAME =~ ^mqv2_[a-f0-9]{20}_seed$ &&
   ${DB_SSLMODE:-} == disable && -z ${DB_PASS:-} && -S "$DB_HOST/.s.PGSQL.${DB_PORT:?}" ]]
IFS= read -r stock < "$here/stock-root"
IFS= read -r stock_sha < "$here/stock-sha"
[[ $stock_sha =~ ^[a-f0-9]{40}$ ]]
[[ $(git -C "$stock" rev-parse --show-toplevel) == "$stock" &&
   $(git -C "$stock" rev-parse HEAD) == "$stock_sha" &&
   -z $(git -C "$stock" status --porcelain=v1 --untracked-files=all) ]]
for file in .env .env.local .env.production .env.production.local; do
  [[ ! -e "$stock/$file" && ! -L "$stock/$file" ]]
done
export RAILS_ENV=production LOCAL_DOMAIN=mastodon.qsql.test WEB_DOMAIN=mastodon.qsql.test
export BUNDLE_FROZEN=true ALLOW_NOPAM=true BOOTSNAP_CACHE_DIR="$V2_FIXTURE_DIR/seed/bootsnap"
export SECRET_KEY_BASE=synthetic-reblog-http-fixture-only ES_ENABLED=false
export ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY=fixture-reblog-primary-key-only
export ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY=fixture-reblog-deterministic-key-only
export ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT=fixture-reblog-derivation-salt-only
(cd -- "$stock" && bundle exec rails db:schema:load)
psql -Xqw -v ON_ERROR_STOP=1 -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -f "$here/seed.sql"
