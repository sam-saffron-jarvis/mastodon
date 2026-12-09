# frozen_string_literal: true

RSpec.configure do |config|
  config.around(:each, clean_committed_records: true) do |example|
    # Unlike a transaction rollback, deletion must explicitly retain rows that
    # db/seeds.rb installed once for the suite. In particular, Fabrication can
    # hold on to a role's original ID and the instance actor has a fixed ID.
    # Protect the instance actor's signing keys along with the actor itself.
    seed_ids = [Doorkeeper::Application, Account, Keypair, UserRole, UsernameBlock].to_h do |model|
      [model, model.unscoped.ids]
    end

    example.run
  ensure
    if seed_ids
      DatabaseCleaner.clean_with(:deletion, except: seed_ids.keys.map(&:table_name))
      seed_ids.each { |model, ids| model.unscoped.where.not(id: ids).delete_all }
      Setting.registrations_mode = 'open'
    end
  end
end
