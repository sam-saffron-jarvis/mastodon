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
end
