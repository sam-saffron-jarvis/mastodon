# frozen_string_literal: true

module NativeConversationRead
  PATH = %r{\A/api/v1/conversations/([1-9][0-9]{0,18})/read\z}
  private_constant :PATH

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/conversations/') && path.ascii_only? && request.post?

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)

    id = path[PATH, 1]
    return false unless id && id.to_i < 2**63
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters.values_at(:id, :action) == [id, 'read'] && request.request_parameters.empty? &&
      request.query_parameters.empty? && request.parameters['id'] == id
  end
end
