# frozen_string_literal: true

module Account::FinderConcern
  extend ActiveSupport::Concern

  class_methods do
    def find_local(username)
      find_remote(username, nil)
    end

    def find_local!(username)
      find_local(username) || raise(Mastodon::Persistence::RecordNotFound)
    end

    def find_remote(username, domain)
      return if domain == 'handle.invalid'

      query = domain.nil? ? AccountQueries::ByUsernameAndDomain.variant(:local) : AccountQueries::ByUsernameAndDomain.variant(:remote)
      binds = { username: username }
      binds[:domain] = domain unless domain.nil?
      row = Account.read { |db| query.call(db, **binds) }
      row && instantiate(row.account_attributes)
    end

    def find_remote!(username, domain)
      find_remote(username, domain) || raise(Mastodon::Persistence::RecordNotFound)
    end

    def representative
      find(Account::INSTANCE_ACTOR_ID).tap do |actor|
        AccountLifecycle::Provision.ensure_signing_key!(actor)
        actor.update!(username: Account::INSTANCE_ACTOR_USERNAME) if actor.username.include?(':')
      end
    rescue Mastodon::Persistence::RecordNotFound
      create!(id: Account::INSTANCE_ACTOR_ID, actor_type: 'Application', locked: true, username: Account::INSTANCE_ACTOR_USERNAME)
    end
  end
end
