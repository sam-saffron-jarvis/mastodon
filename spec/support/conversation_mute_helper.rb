# frozen_string_literal: true

# Seeds and reads conversation_mutes rows without an ActiveRecord model. Tests
# use the same connection as the code under test, so transactional fixtures,
# DatabaseCleaner and explicit transactions keep working.
module ConversationMuteHelper
  def create_conversation_mute(account, conversation)
    connection = ApplicationRecord.connection
    connection.select_value(<<~SQL.squish)
      INSERT INTO conversation_mutes (account_id, conversation_id)
      VALUES (#{connection.quote(account.id)}, #{connection.quote(conversation.id)})
      RETURNING id
    SQL
  end

  def conversation_mute_rows(account = nil, conversation = nil)
    connection = ApplicationRecord.connection
    conditions = []
    conditions << "account_id = #{connection.quote(account.id)}" if account
    conditions << "conversation_id = #{connection.quote(conversation.id)}" if conversation
    where = conditions.empty? ? '' : "WHERE #{conditions.join(' AND ')}"
    connection.select_all(<<~SQL.squish).map do |row|
      SELECT id, account_id, conversation_id FROM conversation_mutes #{where} ORDER BY id
    SQL
      [row['id'].to_i, row['account_id'].to_i, row['conversation_id'].to_i]
    end
  end

  def conversation_mute_ids(account = nil, conversation = nil)
    conversation_mute_rows(account, conversation).map(&:first)
  end

  def conversation_mute_id(account, conversation)
    conversation_mute_ids(account, conversation).first
  end

  def conversation_mute_count(account = nil, conversation = nil)
    conversation_mute_rows(account, conversation).size
  end

  # Seeds many distinct conversations and owner mutes in one statement pair.
  # Used by the purge batch-boundary examples; the base id keeps ranges apart.
  def seed_conversation_mutes(account, count, base)
    connection = ApplicationRecord.connection
    connection.execute(<<~SQL.squish)
      INSERT INTO conversations (id, created_at, updated_at)
      SELECT g, '2026-01-02 03:04:05', '2026-01-02 03:04:05'
      FROM generate_series(#{base}, #{base + count - 1}) g
    SQL
    connection.execute(<<~SQL.squish)
      INSERT INTO conversation_mutes (account_id, conversation_id)
      SELECT #{account.id}, g FROM generate_series(#{base}, #{base + count - 1}) g
    SQL
  end

  # conversation_mutes_id_seq is not transactional: a rolled-back INSERT still
  # burns a value, and a never-used sequence reports last_value 1 with
  # is_called false.
  def conversation_mute_sequence
    last_value, is_called = ApplicationRecord.connection.select_rows('SELECT last_value, is_called FROM conversation_mutes_id_seq').first
    is_called ? last_value.to_i : 0
  end

  # Counts both Active Record and qsql statements, including the savepoint
  # statements Rails issues around a native write.
  def statement_dispatches(&block)
    count = 0
    subscriber = ->(*_args) { count += 1 }
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
      ActiveSupport::Notifications.subscribed(subscriber, 'sql.qsql', &block)
    end
    count
  end

  # Waits until some backend other than this one is blocked on a lock. The
  # private cluster runs one test at a time, so this is the racing INSERT.
  def wait_for_lock_waiter(timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      waiting = ApplicationRecord.connection_pool.with_connection do |connection|
        connection.select_value(<<~SQL.squish).to_i
          SELECT count(*) FROM pg_stat_activity
          WHERE wait_event_type = 'Lock' AND state = 'active' AND pid <> pg_backend_pid()
        SQL
      end
      return true if waiting.positive?
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  def qsql_labels(&block)
    labels = []
    subscriber = ->(_name, _start, _finish, _id, payload) { labels << payload[:label] }
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.qsql', &block)
    labels
  end

  # Captures [label, rows] so a batch test can assert the first/second delete
  # sizes, not just that the rows disappeared.
  def qsql_events(&block)
    events = []
    subscriber = ->(_name, _start, _finish, _id, payload) { events << [payload[:label], payload[:rows]] }
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.qsql', &block)
    events
  end
end

RSpec.configure do |config|
  config.include ConversationMuteHelper
end
