# frozen_string_literal: true

# Reads mutes rows through the replacement API for specs that used the retired
# `Mute` model or its associations. Uses ActiveRecord's connection indirectly
# through NativeMute, so transactional fixtures and rollbacks keep working.
module MuteHelper
  def mute_row(account, target_account)
    NativeMute.lookup(account.id, target_account.id)
  end

  def mute_count(account)
    NativeMute.excluded_ids(account.id).size
  end

  def hide_notifications_for(account, target_account)
    mute_row(account, target_account)&.hide_notifications?
  end

  def mute_expires_at_for(account, target_account)
    mute_row(account, target_account)&.expires_at
  end

  # Counts Active Record and qsql statements. The retired model's specs used
  # `execute_queries`, which only observes sql.active_record.
  def statement_dispatches(&block)
    count = 0
    listener = Qsql.subscribe { |_event| count += 1 }
    begin
      counter = ->(_name, _start, _finish, _id, payload) { count += 1 unless payload[:name] == 'SCHEMA' }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &block)
      count
    ensure
      Qsql.unsubscribe(listener)
    end
  end
end

RSpec.configure do |config|
  config.include MuteHelper
end
