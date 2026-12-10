# frozen_string_literal: true

module NativeFilterCreation
  PATH = '/api/v2/filters'
  CONTEXT = %w(home notifications public thread account).freeze
  # The status modal sends `action` (not `filter_action`). Keep it as-is:
  # the controller ignores it and the category defaults to warn.
  BODY = /\A\{"title":"(?:[^"\\\x00-\x1f]|\\(?:["\\\/bfnrt]|u[0-9A-Fa-f]{4}))*","context":\["home","notifications","public","thread","account"\],"action":"warn"\}\z/
  private_constant :PATH, :CONTEXT, :BODY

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
      request.path_parameters == { controller: 'api/v2/filters', action: 'create' } && request.query_parameters.empty? &&
        modal_params?(request.request_parameters)
    else
      body = request.get_header('rack.input').string
      body.valid_encoding? && BODY.match?(body)
    end
  end

  def modal_params?(params)
    title = params['title']
    return false unless title.is_a?(String)

    fields = { 'title' => title, 'context' => CONTEXT, 'action' => 'warn' }
    params == fields || params == fields.merge('filter' => fields)
  end
  private_class_method :modal_params?
end
