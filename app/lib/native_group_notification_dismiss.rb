# frozen_string_literal: true

module NativeGroupNotificationDismiss
  PATH = %r{\A/api/v2/notifications/(ungrouped-([1-9][0-9]{0,18})|follow--?[0-9]{1,19}|(?:favourite|reblog)-[1-9][0-9]{0,18}--?[0-9]{1,19})/dismiss\z}
  private_constant :PATH

  module_function

  def request_key(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v2/notifications/') && request.get_header('HTTP_AUTHORIZATION') && request.post? && path.ascii_only?
    return unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    match = PATH.match(path)
    return unless match
    return if match[2] && match[2].to_i >= 2**63

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return unless (uri || original) == path && (original.nil? || original == path)
    return unless NativeApiAuth.canonical_bodyless_bearer?(request)

    key = match[1]
    if request.respond_to?(:path_parameters)
      return unless request.path_parameters.values_at(:group_key, :action) == [key, 'dismiss'] &&
                    request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['group_key'] == key
    end

    key
  end
end
