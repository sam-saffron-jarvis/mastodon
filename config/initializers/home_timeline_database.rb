# frozen_string_literal: true

Rails.application.config.after_initialize do |app|
  HomeTimelineDatabase.configure(ActiveRecord::Base.configurations, app.config.qsql, replica: DatabaseHelper.replica_enabled?)

  # The existing serializers still use model attribute types for qsql rows.
  # Resolve those types at boot rather than making the first request open an
  # Active Record connection just to look up column or primary key metadata.
  # Like qsql compilation, skip this for schema creation and asset builds.
  next unless Rails.env.production?
  next if app.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

  ApplicationRecord.connection_pool.with_connection(prevent_permanent_checkout: true) do
    [Account, AccountStat, Collection, Conversation, CustomEmoji, Doorkeeper::AccessToken, Doorkeeper::Application,
     MediaAttachment, Mention, Notification, Poll, PreviewCard, PreviewCardsStatus, Quote, Report,
     Status, StatusStat, Tag, TaggedObject, User, UserRole, WebauthnCredential].each do |model|
      model.load_schema
      model.primary_key
    end
  end
end
