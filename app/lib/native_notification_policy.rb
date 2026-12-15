# frozen_string_literal: true

module NativeNotificationPolicy
  module_function

  def browser_request?(request)
    path = '/api/v2/notifications/policy'
    return false unless request.path_info == path && request.get? && request.script_name.empty? && request.query_string.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless NativeApiAuth.canonical_read_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters.empty? && (request.path_parameters.keys - %i(controller action)).empty?
  end
end
