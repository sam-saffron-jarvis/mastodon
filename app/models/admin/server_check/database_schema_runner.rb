# frozen_string_literal: true

class Admin::ServerCheck::DatabaseSchemaRunner
  include Admin::ServerCheck::Runner

  def authorized?(user)
    user.can?(:view_devops)
  end

  def run
    if needs_migration?
      pending
    else
      ok
    end
  end

  private

  def needs_migration?
    if Mastodon::QsqlRuntime.ar_free?
      applied = Admin::ServerCheck.read do |db|
        Admin::ServerCheckQueries::SchemaVersions.call(db).map(&:version)
      end
      expected = Dir.glob(Rails.root.join('db/migrate/*.rb')).map { |path| File.basename(path)[/\A(\d+)_/, 1] }.compact
      (expected - applied).any?
    else
      ActiveRecord::Base.connection_pool.migration_context.needs_migration?
    end
  end
end
