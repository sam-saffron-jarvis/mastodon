# frozen_string_literal: true

Rails.application.config.after_initialize do |app|
  next if Mastodon::QsqlRuntime.ar_free?

  HomeTimelineDatabase.configure_sidecar!(app) if Qsql.direct_source
end
