# frozen_string_literal: true

module NativeNotificationDismiss
  PATH = %r{\A/api/v1/notifications/([1-9][0-9]{0,18})/dismiss\z}
  private_constant :PATH

  module_function

  def request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/notifications/') && request.get_header('HTTP_AUTHORIZATION') && request.post? && path.ascii_only?
    return unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    id = path[PATH, 1]
    return unless id && id.to_i < 2**63

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return unless (uri || original) == path && (original.nil? || original == path)
    return unless NativeApiAuth.canonical_bodyless_bearer?(request)

    if request.respond_to?(:path_parameters)
      return unless request.path_parameters.values_at(:id, :action) == [id, 'dismiss'] &&
                    request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['id'] == id
    end

    id.to_i
  end

  def find(account, id)
    model = Notification
    return unless account.instance_of?(Account) && account.local? && account.persisted?
    return unless ActiveRecord.query_transformers.empty? && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    return if account.association(:notifications).loaded?

    result = HomeTimelineDatabase.read_status_creation(model) do |db|
      [NativeNotificationDismissQueries::OwnedNotification.call(db, account_id: account.id, id:)]
    end
    [NativeApiAuth.instantiate(model, result.first&.to_h&.stringify_keys)] if result
  end

  def call(account_id, id)
    # Active Record accepts additional ID shapes. Keep its parser on those requests.
    return unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63

    row = Qsql.with { |db| NativeNotificationDismissQueries::OwnedNotification.call(db, account_id:, id: id.to_i) }
    unless row
      # A valid scoped miss is terminal. Retrying through Active Record could
      # delete a row inserted between the probe and the second lookup.
      raise Mastodon::Persistence::RecordNotFound.new("Couldn't find Notification with 'id'=#{id}", 'Notification', 'id', id)
    end

    # Dismiss, unlike clear, must reconcile the sender's notification request.
    Notification.instantiate(row.to_h.stringify_keys).destroy!
  end
end
