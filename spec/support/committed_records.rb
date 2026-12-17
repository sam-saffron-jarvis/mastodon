# frozen_string_literal: true

# Committed fixtures bypass transactional rollback, so cleanup uses explicit
# test-only SQL against the seeded tables instead of production model relations.
committed_seed_tables = %w(oauth_applications accounts keypairs user_roles username_blocks).freeze

committed_seed_ids = lambda do
  ActiveRecord::Base.connection_pool.with_connection do |connection|
    committed_seed_tables.to_h do |table|
      quoted_table = connection.quote_table_name(table)
      primary_key = connection.quote_column_name('id')
      [table, connection.select_values("SELECT #{primary_key} FROM #{quoted_table}").map(&:to_i)]
    end
  end
end

delete_non_seed_rows = lambda do |seed_ids|
  ActiveRecord::Base.connection_pool.with_connection do |connection|
    seed_ids.each do |table, ids|
      quoted_table = connection.quote_table_name(table)
      primary_key = connection.quote_column_name('id')
      if ids.empty?
        connection.delete("DELETE FROM #{quoted_table}")
      else
        quoted_ids = ids.map { |id| connection.quote(id) }.join(', ')
        connection.delete("DELETE FROM #{quoted_table} WHERE #{primary_key} NOT IN (#{quoted_ids})")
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
      DatabaseCleaner.clean_with(:deletion, except: seed_ids.keys)
      delete_non_seed_rows.call(seed_ids)
      Setting.registrations_mode = 'open'
    end
  end
end
