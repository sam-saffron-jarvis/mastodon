# frozen_string_literal: true

module NativeStatusMute
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/(un)?mute\z}
  private_constant :PATH

  module_function

  def request_id(request)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    return unless request.get_header('HTTP_AUTHORIZATION') && request.post?

    path = request.get_header('PATH_INFO')
    return unless path&.ascii_only?

    match = PATH.match(path)
    id = match&.[](1)
    return unless id && id.to_i < 2**63
    return unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return unless (uri || original) == path && (original.nil? || original == path)
    return unless NativeApiAuth.canonical_bodyless_bearer?(request)

    if request.respond_to?(:path_parameters)
      action = match[2] ? 'destroy' : 'create'
      return unless request.path_parameters.values_at(:status_id, :action) == [id, action] &&
                    request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['status_id'] == id
    end

    id.to_i
  end

  def status(id)
    return unless ActiveRecord.query_transformers.empty? && !Status.current_scope && !Status.global_current_scope &&
                  Status.scope_for_association.values == Status.unscoped.recent.kept.values

    result = HomeTimelineDatabase.read_status_creation(Status) do |db|
      [NativeStatusCreationQueries::RequestedQuoteStatus.call(db, id:)]
    end
    [NativeApiAuth.instantiate(Status, result.first&.to_h&.stringify_keys)] if result
  end
end
