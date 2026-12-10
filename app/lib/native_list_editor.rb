# frozen_string_literal: true

module NativeListEditor
  PATH = '/api/v1/lists'
  MEMBER_PATH = %r{\A/api/v1/lists/([1-9][0-9]{0,18})\z}
  # Match compact JSON.stringify without reading the body stream.
  JSON_STRING = /"(?:[^"\\\x00-\x1f]|\\(?:["\\\/bfnrt]|u[0-9A-Fa-f]{4}))*"/
  OPTIONS = /,"exclusive":(?:true|false),"replies_policy":#{JSON_STRING}/
  CREATE_BODY = /\A\{"title":#{JSON_STRING}(?:#{OPTIONS})?\}\z/
  UPDATE_BODY = /\A\{"id":"([1-9][0-9]{0,18})","title":#{JSON_STRING}#{OPTIONS}\}\z/
  private_constant :PATH, :MEMBER_PATH, :JSON_STRING, :OPTIONS, :CREATE_BODY, :UPDATE_BODY

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless request.get_header('HTTP_AUTHORIZATION')

    id = nil
    if path == PATH && request.post?
      action = 'create'
    elsif path&.start_with?('/api/v1/lists/') && path.ascii_only? && request.put?
      id = path[MEMBER_PATH, 1]
      max = NativeApiAuth::MAX_RELATIONSHIP_ID
      return false unless id && (id.size < max.size || id <= max)

      action = 'update'
    else
      return false
    end
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('SCRIPT_NAME').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == path && (original.nil? || original == path)
    return false unless NativeApiAuth.canonical_json_bearer?(request)
    return false if request.get_header('rack.request.form_hash').present?

    if request.respond_to?(:path_parameters)
      route = { controller: 'api/v1/lists', action: }
      route[:id] = id if id
      request.path_parameters == route && request.query_parameters.empty? &&
        list_params?(request.request_parameters, id)
    else
      body = request.get_header('rack.input').string
      return false unless body.valid_encoding?

      id ? body[UPDATE_BODY, 1] == id : CREATE_BODY.match?(body)
    end
  end

  def list_params?(params, id)
    fields = { 'title' => params['title'] }
    return false unless fields['title'].is_a?(String)

    if id || params.key?('exclusive') || params.key?('replies_policy')
      exclusive, policy = params.values_at('exclusive', 'replies_policy')
      return false unless (exclusive == true || exclusive == false) && policy.is_a?(String)

      fields.merge!('exclusive' => exclusive, 'replies_policy' => policy)
    end
    return params == fields || params == fields.merge('list' => fields) unless id
    return false unless params['id'] == id

    with_id = fields.merge('id' => id)
    params == with_id || params == with_id.merge('list' => with_id) || params == with_id.merge('list' => fields)
  end
  private_class_method :list_params?
end
