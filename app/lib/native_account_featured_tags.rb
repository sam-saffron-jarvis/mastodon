# frozen_string_literal: true

module NativeAccountFeaturedTags
  PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/featured_tags\z}
  ROUTE_KEYS = %i(account_id).freeze
  private_constant :PATH, :ROUTE_KEYS

  module_function

  def direct_request?(request)
    path = request.path_info
    return false unless request.get? && path.start_with?('/api/v1/accounts/') && path.end_with?('/featured_tags')

    return false unless path.ascii_only? && PATH.match?(path)
    return false unless NativeApiAuth.canonical_empty_get?(request, path, route_keys: ROUTE_KEYS)

    !request.respond_to?(:path_parameters) || request.path_parameters[:account_id] == path[PATH, 1]
  end
end
