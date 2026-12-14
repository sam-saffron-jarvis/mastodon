# frozen_string_literal: true

class ActivityPub::PostUpgradeWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull'

  def perform(domain)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      PostUpgradeQueries::UpdateOstatusWebfinger.call(db, domain: domain)
    end
  end
end
