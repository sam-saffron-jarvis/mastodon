# frozen_string_literal: true

module NativeAccountActionAuth
  PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/(mute|unmute|block|unblock)\z}
  DURATIONS = [0, 21_600, 86_400, 604_800, 2_592_000].freeze
  BODY = /\A\{"notifications":(?:true|false),"duration":(?:#{DURATIONS.join('|')})\}\z/
  private_constant :PATH, :DURATIONS, :BODY

  module_function

  def request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/accounts/') && path.end_with?('/mute', '/unmute', '/block', '/unblock') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?

    match = PATH.match(path)
    return false unless match && match[1].to_i < 2**63

    id, action = match.captures
    return false unless %w(QUERY_STRING SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == path && (original.nil? || original == path)
    return bodyless_action?(request, id, action) unless action == 'mute'
    return false unless NativeApiAuth.canonical_json_bearer?(request)
    return false if request.get_header('rack.request.form_hash').present?

    if request.respond_to?(:path_parameters)
      request.path_parameters == { controller: 'api/v1/accounts', action: 'mute', id: } && request.query_parameters.empty? &&
        request.parameters['id'] == id && mute_params?(request.request_parameters)
    else
      body = request.get_header('rack.input').string
      body.ascii_only? && BODY.match?(body)
    end
  end

  def bodyless_action?(request, id, action)
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)
    return false if request.get_header('rack.request.form_hash').present?
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/accounts', action:, id: } && request.query_parameters.empty? &&
      request.request_parameters.empty? && request.parameters['id'] == id
  end
  private_class_method :bodyless_action?

  def mute_params?(params)
    notifications = params['notifications']
    duration = params['duration']
    return false unless (notifications == true || notifications == false) && duration.is_a?(Integer) && DURATIONS.include?(duration)

    fields = { 'notifications' => notifications, 'duration' => duration }
    params == fields || params == fields.merge('account' => {})
  end
  private_class_method :mute_params?
end
