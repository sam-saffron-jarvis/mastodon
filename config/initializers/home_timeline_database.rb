# frozen_string_literal: true

Rails.application.config.after_initialize do |app|
  next if Mastodon::QsqlRuntime.ar_free?

  HomeTimelineDatabase.configure_sidecar!(app) if Qsql.direct_source

  # The typed first bookmark page no longer warms the generated HABTM
  # join model; Rails still uses it for cursor pages on the same pool.
  if Rails.env.production? && !app.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1' && Status.respond_to?(:reflect_on_association)
    ApplicationRecord.connection_pool.with_connection(prevent_permanent_checkout: true) do
      join = Status.reflect_on_association(:tags).join_table
      Status.schema_cache.columns_hash(join)
      Status.schema_cache.primary_keys(join)
    end
  end

  if Status.respond_to?(:_reflect_on_association)
    HomeTimelineDatabase.warm_follow_metadata(app.config.qsql)
    HomeTimelineDatabase.warm_quote_tag_metadata(app.config.qsql)
  end
  PostStatusService::StandaloneQuoteFinalSave.prepare! if Rails.env.production? && Status.respond_to?(:connection_pool)
  if (HomeTimelineDatabase.default_quote_creation_enabled? || (Rails.env.production? && ENV['QSQL_WRITE_EXPERIMENT'] == '1')) &&
     !app.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1'
    NativeQuoteRender.prepare_direct_reads if Status.respond_to?(:connection_pool)
  end
end
