# frozen_string_literal: true

Rails.application.config.after_initialize do |app|
  HomeTimelineDatabase.configure(ActiveRecord::Base.configurations, app.config.qsql, replica: DatabaseHelper.replica_enabled?)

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
    HomeTimelineDatabase.warm_follow_metadata(app.config.qsql)
  end
end
