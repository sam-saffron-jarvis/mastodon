# frozen_string_literal: true

Rails.application.config.after_initialize do |app|
  HomeTimelineDatabase.configure_sidecar!(app) if Qsql.direct_source

  # The gem's ViewerlessStatus projection warms Status on the boot pool.
  # Warm remaining qsql serializer metadata to avoid a first-request checkout.
  # Like qsql compilation, skip this for schema creation and asset builds.
  next unless Rails.env.production?
  next if app.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

  ApplicationRecord.connection_pool.with_connection(prevent_permanent_checkout: true) do
    [Account, AccountStat, Collection, Conversation, CustomEmoji, Doorkeeper::AccessToken, Doorkeeper::Application,
     MediaAttachment, Mention, Notification, Poll, PreviewCard, PreviewCardsStatus, Quote, Report,
     StatusStat, Tag, TaggedObject, User, UserRole, WebauthnCredential].each do |model|
      model.load_schema
      model.primary_key
    end
    # The typed first bookmark page no longer warms the generated HABTM
    # join model; Rails still uses it for cursor pages on the same pool.
    join = Status.reflect_on_association(:tags).join_table
    Status.schema_cache.columns_hash(join)
    Status.schema_cache.primary_keys(join)
    HomeTimelineDatabase.warm_follow_metadata(app.config.qsql)
  end
end
