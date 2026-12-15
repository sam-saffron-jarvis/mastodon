# frozen_string_literal: true

module NativeNotificationQueries
  extend Qsql::Queries

  PollOwner = one 'SELECT domain FROM accounts WHERE id = :id'
end
