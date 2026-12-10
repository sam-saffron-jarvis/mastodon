# frozen_string_literal: true

module NativeFilterStatus
  PATH = %r{\A/api/v2/filters/([1-9][0-9]{0,18})/statuses\z}
  ID = /\A[1-9][0-9]{0,18}\z/
  BODY = /\A\{"filter_id":"([1-9][0-9]{0,18})","status_id":"([1-9][0-9]{0,18})"\}\z/
  private_constant :PATH, :ID, :BODY

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v2/filters/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    id = path[PATH, 1]
    return false unless id && id.to_i < 2**63
    return false unless request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path
    return false unless NativeApiAuth.canonical_json_bearer?(request)
    return false if request.get_header('rack.request.form_hash').present?

    if request.respond_to?(:path_parameters)
      expected = { controller: 'api/v2/filters/statuses', action: 'create', filter_id: id }
      request.path_parameters == expected && request.query_parameters.empty? && status_params?(request.request_parameters, id)
    else
      # Do not consume or decode the body in the throttle. Recognize only the
      # compact client representation; Rails still supplies the status ID.
      body = request.get_header('rack.input').string
      match = BODY.match(body) if body.ascii_only?
      match && match[1] == id && match[2].to_i < 2**63
    end
  end

  def status_params?(params, id)
    status_id = params['status_id']
    return false unless params['filter_id'] == id && status_id.is_a?(String) && ID.match?(status_id) && status_id.to_i < 2**63

    expected = { 'filter_id' => id, 'status_id' => status_id }
    # ParamsWrapper copies only Status attributes; neither ID is a column.
    params == expected || params == expected.merge('status' => {})
  end
  private_class_method :status_params?
end
