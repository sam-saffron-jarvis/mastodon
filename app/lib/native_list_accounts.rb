# frozen_string_literal: true

module NativeListAccounts
  PATH = %r{\A/api/v1/lists/([1-9][0-9]{0,18})/accounts\z}
  MEMBERSHIP_BODY = /\A\{"account_ids":\[(?:"[1-9][0-9]{0,17}"(?:,"[1-9][0-9]{0,17}"){0,49})?\]\}\z/
  private_constant :PATH, :MEMBERSHIP_BODY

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

  def add_request_id(request)
    path = request.get_header('PATH_INFO')
    return unless path&.start_with?('/api/v1/lists/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?

    id = path[PATH, 1]
    return unless id && id.to_i < 2**63
    return unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }
    return unless request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return if original && original != path
    return unless NativeApiAuth.canonical_json_bearer?(request)
    return if request.get_header('rack.request.form_hash').present?

    if request.respond_to?(:path_parameters)
      expected = { controller: 'api/v1/lists/accounts', action: 'create', list_id: id }
      return unless request.path_parameters == expected && request.query_parameters.empty?
      return unless request.parameters['list_id'] == id && membership_params?(request.request_parameters)
    else
      # Check the bounded browser representation without reading the stream.
      # Other JSON should not pay for a snapshot it cannot consume.
      body = request.get_header('rack.input').string
      return unless body.ascii_only? && MEMBERSHIP_BODY.match?(body)
    end

    id.to_i
  end

  def membership_params?(params)
    ids = params['account_ids']
    return false unless ids.is_a?(Array) && ids.length <= 50 && ids.all? { |id| id.is_a?(String) && /\A[1-9][0-9]{0,17}\z/.match?(id) }

    # ParamsWrapper selects Account attributes, which excludes account_ids,
    # so it may add an empty account object to the parsed parameters.
    params == { 'account_ids' => ids } || params == { 'account_ids' => ids, 'account' => {} }
  end
  private_class_method :membership_params?

end
