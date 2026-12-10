# frozen_string_literal: true

module NativeNotificationRequest
  WRITE_PATH = %r{\A/api/v1/notifications/requests/([1-9][0-9]{0,18})/(accept|dismiss)\z}
  SHOW_PATH = %r{\A/api/v1/notifications/requests/([1-9][0-9]{0,18})\z}
  private_constant :WRITE_PATH, :SHOW_PATH

  module_function

  def write_request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/notifications/requests/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return unless request.get_header('QUERY_STRING').to_s.empty?
    return unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    match = WRITE_PATH.match(path)
    return unless match

    id = match[1]
    return unless id.to_i < 2**63

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return unless (uri || original) == path && (original.nil? || original == path)
    return unless NativeApiAuth.canonical_bodyless_bearer?(request)

    if request.respond_to?(:path_parameters)
      return unless request.path_parameters == { controller: 'api/v1/notifications/requests', action: match[2], id: } &&
                    request.request_parameters.empty? && request.query_parameters.empty?
    end

    id.to_i
  end

  def show_request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/notifications/requests/') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return unless request.get_header('QUERY_STRING').to_s.empty?
    return unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[SHOW_PATH, 1]
    return unless id && id.to_i < 2**63 && NativeApiAuth.canonical_empty_get?(request, path, route_keys: [:id])
    return if request.respond_to?(:path_parameters) && request.path_parameters != { controller: 'api/v1/notifications/requests', action: 'show', id: }

    id.to_i
  end

  def find(account, id)
    model = NotificationRequest
    return unless account.instance_of?(Account) && account.local? && account.persisted?
    return unless ActiveRecord.query_transformers.empty? && !model.current_scope && !model.global_current_scope && !model.default_scopes?

    result = HomeTimelineDatabase.read_status_creation(model) do |db|
      [NativeNotificationRequestQueries::OwnedById.call(db, account_id: account.id, id:)]
    end
    [NativeApiAuth.instantiate(model, result.first&.to_h&.stringify_keys)] if result
  end
end
