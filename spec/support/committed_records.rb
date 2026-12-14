# frozen_string_literal: true

# Committed fixtures bypass transactional rollback, so cleanup uses explicit
# test-only SQL against the seeded tables instead of production model relations.
committed_seed_models = [Doorkeeper::Application, Account, Keypair, UserRole, UsernameBlock].freeze

committed_seed_ids = lambda do
  ActiveRecord::Base.connection_pool.with_connection do |connection|
    committed_seed_models.to_h do |model|
      table = connection.quote_table_name(model.table_name)
      primary_key = connection.quote_column_name(model.primary_key || 'id')
      [model, connection.select_values("SELECT #{primary_key} FROM #{table}").map(&:to_i)]
    end
  end
end

delete_non_seed_rows = lambda do |seed_ids|
  ActiveRecord::Base.connection_pool.with_connection do |connection|
    seed_ids.each do |model, ids|
      table = connection.quote_table_name(model.table_name)
      primary_key = connection.quote_column_name(model.primary_key || 'id')
      if ids.empty?
        connection.delete("DELETE FROM #{table}")
      else
        quoted_ids = ids.map { |id| connection.quote(id) }.join(', ')
        connection.delete("DELETE FROM #{table} WHERE #{primary_key} NOT IN (#{quoted_ids})")
      end
    end
  end
end

RSpec.configure do |config|
  config.around(:each, clean_committed_records: true) do |example|
    # Unlike a transaction rollback, deletion must explicitly retain rows that
    # db/seeds.rb installed once for the suite. In particular, Fabrication can
    # hold on to a role's original ID and the instance actor has a fixed ID.
    # Protect the instance actor's signing keys along with the actor itself.
    seed_ids = committed_seed_ids.call

    example.run
  ensure
    if seed_ids
      DatabaseCleaner.clean_with(:deletion, except: seed_ids.keys.map(&:table_name))
      delete_non_seed_rows.call(seed_ids)
      Setting.registrations_mode = 'open'
    end
  end
end
