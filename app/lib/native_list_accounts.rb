# frozen_string_literal: true

module NativeListAccounts
  PATH = %r{\A/api/v1/lists/([1-9][0-9]{0,18})/accounts\z}
  private_constant :PATH

  module_function

  def request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/lists/') && path.ascii_only? && request.get?
    return unless request.get_header('HTTP_AUTHORIZATION')
    return unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[PATH, 1]
    return unless id && id.to_i < 2**63
    return unless NativeApiAuth.canonical_empty_get?(request, path, route_keys: [:list_id])
    return if request.respond_to?(:path_parameters) && request.path_parameters[:list_id] != id

    id.to_i
  end
end
