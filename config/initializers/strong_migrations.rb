# frozen_string_literal: true

unless Mastodon::QsqlRuntime.ar_free?
  StrongMigrations.start_after = 2017_09_24_022025
  StrongMigrations.target_version = 14
end
