# frozen_string_literal: true

module NativeNotificationPolicy
  class Policy < ActiveModelSerializers::Model
    attributes :record, :pending_requests_count, :pending_notifications_count

    delegate :for_not_following, :for_not_followers, :for_new_accounts, :for_private_mentions,
             :for_limited_accounts, :for_bots, to: :record
  end
  private_constant :Policy

  module_function

  def browser_request?(request)
    path = '/api/v2/notifications/policy'
    return false unless request.path_info == path && request.get? && request.script_name.empty? && request.query_string.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless NativeApiAuth.canonical_read_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters.empty? && (request.path_parameters.keys - %i(controller action)).empty?
  end

  def load_direct(account)
    return unless [Account, NotificationPolicy, NotificationRequest].all? do |model|
      model.connection_pool.equal?(NotificationPolicy.connection_pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end

    account_id = account.id
    HomeTimelineDatabase.read_status_creation(NotificationPolicy) do |db|
      # Preserve policy selection before calculating the sender summary.
      row = NativeNotificationPolicyQueries::Policy.call(db, account_id:)
      record = row ? NotificationPolicy.instantiate(row.attributes) : NotificationPolicy.new(account:)
      summary = NativeNotificationPolicyQueries::Summary.call(db, account_id:)
      Policy.new(record:, pending_requests_count: summary.pending_requests_count, pending_notifications_count: summary.pending_notifications_count)
    end
  end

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
