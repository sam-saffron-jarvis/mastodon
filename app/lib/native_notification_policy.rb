# frozen_string_literal: true

module NativeNotificationPolicy
  class Policy < ActiveModelSerializers::Model
    attributes :record, :pending_requests_count, :pending_notifications_count

    delegate :for_not_following, :for_not_followers, :for_new_accounts, :for_private_mentions,
             :for_limited_accounts, :for_bots, to: :record
  end
  private_constant :Policy

  module_function

  def load(account_id)
    policy, summary = Qsql.with do |db|
      db.pipeline do |batch|
        [batch.call(NativeNotificationPolicyQueries::Policy, account_id:),
         batch.call(NativeNotificationPolicyQueries::Summary, account_id:)]
      end
    end

    row = policy.value
    counts = summary.value
    record = row ? NotificationPolicy.instantiate(row.attributes) : NotificationPolicy.new(account_id:)
    Policy.new(record:, pending_requests_count: counts.pending_requests_count, pending_notifications_count: counts.pending_notifications_count)
  end
end
