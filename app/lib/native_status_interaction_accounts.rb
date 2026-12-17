# frozen_string_literal: true

module NativeStatusInteractionAccounts
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/(?:favourited_by|reblogged_by)\z}
  PAGE_QUERY = /\A(?:limit|max_id|since_id)=[1-9][0-9]{0,18}(?:&(?:limit|max_id|since_id)=[1-9][0-9]{0,18}){0,2}\z/
  MAX_PAGE_QUERY_BYTES = 'limit=9223372036854775807&max_id=9223372036854775807&since_id=9223372036854775807'.bytesize
  private_constant :PATH, :PAGE_QUERY, :MAX_PAGE_QUERY_BYTES

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/statuses/') && path.end_with?('/favourited_by', '/reblogged_by') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= MAX_PAGE_QUERY_BYTES && query.ascii_only? && PAGE_QUERY.match?(query))
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[PATH, 1]
    return false unless id && signed_id?(id)

    target = query.empty? ? path : "#{path}?#{query}"
    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)

    options = {}
    unless query.empty?
      query.split('&').each do |pair|
        key, value = pair.split('=', 2)
        return false if options.key?(key) || !signed_id?(value)

        options[key] = value
      end
    end
    return true unless request.respond_to?(:path_parameters)

    controller = path.end_with?('/favourited_by') ? 'api/v1/statuses/favourited_by_accounts' : 'api/v1/statuses/reblogged_by_accounts'
    request.path_parameters == { controller:, action: 'index', status_id: id } &&
      request.request_parameters.empty? && request.query_parameters == options && options.all? { |key, value| request.parameters[key] == value }
  end

  def signed_id?(id)
    max = NativeApiAuth::MAX_RELATIONSHIP_ID
    id.size < max.size || id <= max
  end
  private_class_method :signed_id?
end
