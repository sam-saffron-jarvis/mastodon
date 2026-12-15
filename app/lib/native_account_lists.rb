# frozen_string_literal: true

module NativeAccountLists
  PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/lists\z}
  private_constant :PATH

  module_function

  def request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/accounts/') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return unless request.get_header('QUERY_STRING').to_s.empty?
    return unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[PATH, 1]
    return unless id && id.to_i < 2**63 && NativeApiAuth.canonical_empty_get?(request, path, route_keys: [:account_id])
    return if request.respond_to?(:path_parameters) && request.path_parameters != { controller: 'api/v1/accounts/lists', action: 'index', account_id: id }

    id.to_i
  end
end
