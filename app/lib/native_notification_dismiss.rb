# frozen_string_literal: true

module NativeNotificationDismiss
  module_function

  def call(account_id, id)
    # Active Record accepts additional ID shapes. Keep its parser on those requests.
    return unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63

    row = Qsql.with { |db| NativeNotificationDismissQueries::OwnedNotification.call(db, account_id:, id: id.to_i) }
    unless row
      # A valid scoped miss is terminal. Retrying through Active Record could
      # delete a row inserted between the probe and the second lookup.
      raise ActiveRecord::RecordNotFound.new("Couldn't find Notification with 'id'=#{id}", 'Notification', 'id', id)
    end

    # Dismiss, unlike clear, must reconcile the sender's notification request.
    Notification.instantiate(row.to_h.stringify_keys).destroy!
  end
end
