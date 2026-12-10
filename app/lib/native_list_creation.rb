# frozen_string_literal: true

module NativeListCreation
  PATH = '/api/v1/lists'
  # JSON.stringify in the editor and in quick-add sends title first. Match the
  # compact transport without parsing or consuming the body in the throttle.
  JSON_STRING = /"(?:[^"\\\x00-\x1f]|\\(?:["\\\/bfnrt]|u[0-9A-Fa-f]{4}))*"/
  BODY = /\A\{"title":#{JSON_STRING}(?:,"exclusive":(?:true|false),"replies_policy":#{JSON_STRING})?\}\z/
  private_constant :PATH, :JSON_STRING, :BODY

  module_function

  def request?(request)
    return false unless request.get_header('PATH_INFO') == PATH && request.post? && request.get_header('HTTP_AUTHORIZATION')
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('SCRIPT_NAME').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == PATH && (original.nil? || original == PATH)
    return false unless NativeApiAuth.canonical_json_bearer?(request)
    return false if request.get_header('rack.request.form_hash').present?

    if request.respond_to?(:path_parameters)
      request.path_parameters == { controller: 'api/v1/lists', action: 'create' } && request.query_parameters.empty? &&
        list_params?(request.request_parameters)
    else
      body = request.get_header('rack.input').string
      body.valid_encoding? && BODY.match?(body)
    end
  end

  def list_params?(params)
    fields = { 'title' => params['title'] }
    return false unless fields['title'].is_a?(String)

    if params.key?('exclusive') || params.key?('replies_policy')
      exclusive, policy = params.values_at('exclusive', 'replies_policy')
      return false unless (exclusive == true || exclusive == false) && policy.is_a?(String)

      fields.merge!('exclusive' => exclusive, 'replies_policy' => policy)
    end
    params == fields || params == fields.merge('list' => fields)
  end
  private_class_method :list_params?
end
