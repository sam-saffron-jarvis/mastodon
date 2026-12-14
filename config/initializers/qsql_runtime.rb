# frozen_string_literal: true

# With QSQL_AR_FREE=1, Qsql.with uses a standalone Qsql::Pool connection source
# (raw libpq via pg) instead of Active Record's lease. The qsql Railtie has
# already built the configured placeholder source; replace it before
# after_initialize boots queries and validates writes.
require_relative '../../lib/mastodon/qsql_plain_rails'
Mastodon::QsqlPlainRails.install!
Mastodon::QsqlRuntime.install_error_compat!

if Mastodon::QsqlRuntime.ar_free?
  settings = Rails.application.config.qsql
  pool_size = Rails.application.config.x.qsql_ar_free_pool_size
  Qsql.source = Mastodon::QsqlRuntime::StandaloneSource.new(
    pool_size: pool_size,
    allowed_writes: settings.allowed_writes,
    prepare: settings.prepare,
    max_prepared: settings.max_prepared,
    pooler: settings.pooler
  )
  # In the single-pool AR-free runtime the direct source is the same
  # standalone source; callers that pass allowed_writes: still get the
  # validated per-call grant scope.
  Qsql.direct_source = Qsql.source
else
  Mastodon::QsqlRuntime.install_ar_owner_compat!
end
