# frozen_string_literal: true

module NativePollVote
  PATH = %r{\A/api/v1/polls/([1-9][0-9]{0,18})/votes\z}
  CHOICE = /\A(?:0|[1-9][0-9]{0,2})\z/
  BODY = /\A\{"choices":\["(?:0|[1-9][0-9]{0,2})"(?:,"(?:0|[1-9][0-9]{0,2})"){0,49}\]\}\z/
  private_constant :PATH, :CHOICE, :BODY

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/polls/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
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
      expected = { controller: 'api/v1/polls/votes', action: 'create', poll_id: id }
      request.path_parameters == expected && request.query_parameters.empty? && choices_params?(request.request_parameters)
    else
      # Do not consume or decode the body in the throttle. Recognize only the
      # compact client representation; Rails still supplies the choices.
      body = request.get_header('rack.input').string
      body.ascii_only? && BODY.match?(body)
    end
  end

  def choices_params?(params)
    choices = params['choices']
    return false unless choices.is_a?(Array) && choices.length.between?(1, 50) && choices.all? { |choice| choice.is_a?(String) && CHOICE.match?(choice) }

    params == { 'choices' => choices } || params == { 'choices' => choices, 'vote' => { 'choices' => choices } }
  end
  private_class_method :choices_params?
end
