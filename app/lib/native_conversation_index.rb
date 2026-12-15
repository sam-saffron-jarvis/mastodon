# frozen_string_literal: true

module NativeConversationIndex
  PATH = '/api/v1/conversations'
  PAGE_QUERY = /\A(?:limit|max_id|min_id|since_id)=[1-9][0-9]{0,18}(?:&(?:limit|max_id|min_id|since_id)=[1-9][0-9]{0,18}){0,3}\z/
  private_constant :PATH, :PAGE_QUERY

  module_function

  def request?(request)
    return false unless request.get_header('PATH_INFO') == PATH && request.get?

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.ascii_only? && PAGE_QUERY.match?(query))
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    target = query.empty? ? PATH : "#{PATH}?#{query}"
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)

    options = {}
    unless query.empty?
      query.split('&').each do |pair|
        key, value = pair.split('=', 2)
        return false if options.key?(key) || value.to_i > 2**63 - 1

        options[key] = value
      end
    end
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/conversations', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options && options.all? { |key, value| request.parameters[key] == value }
  end
end
