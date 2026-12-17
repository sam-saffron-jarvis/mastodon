# frozen_string_literal: true

module NativeProfileConnections
  PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/(followers|following|endorsements)\z}
  PAGE_QUERY = /\A(?:limit|max_id|since_id)=[1-9][0-9]{0,18}(?:&(?:limit|max_id|since_id)=[1-9][0-9]{0,18}){0,2}\z/
  CONTROLLERS = {
    'followers' => 'api/v1/accounts/follower_accounts',
    'following' => 'api/v1/accounts/following_accounts',
    'endorsements' => 'api/v1/accounts/endorsements',
  }.freeze
  private_constant :PATH, :PAGE_QUERY, :CONTROLLERS

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/accounts/') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= 80 && query.ascii_only? && PAGE_QUERY.match?(query))

    match = PATH.match(path)
    return false unless match

    id = match[1]
    return false unless id.to_i < 2**63

    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    target = query.empty? ? path : "#{path}?#{query}"
    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)

    options = {}
    unless query.empty?
      query.split('&').each do |pair|
        key, value = pair.split('=', 2)
        return false if options.key?(key) || value.to_i >= 2**63

        options[key] = value
      end
    end
    return true unless request.respond_to?(:path_parameters)

    controller = CONTROLLERS.fetch(match[2])
    request.path_parameters == { controller:, action: 'index', account_id: id } &&
      request.request_parameters.empty? && request.query_parameters == options && options.all? { |key, value| request.parameters[key] == value }
  end
end
