# frozen_string_literal: true

module NativeUnbookmarkReads
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/unbookmark\z}
  private_constant :PATH

  module_function

  # Called both before throttle snapshot capture and after routing. An opt-in
  # header alone is not a marker; the controller must claim the cached snapshot.
  def request?(request)
    return false unless ENV['QSQL_UNBOOKMARK_EXPERIMENT'] == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1'
    return false unless request.get_header('REQUEST_METHOD') == 'POST' && request.get_header('HTTP_COOKIE').to_s.empty?
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('QUERY_STRING').to_s.empty?

    path = request.path_info
    return false unless request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path

    id = path[PATH, 1]
    return false unless id && id.to_i < (2**63) && bodyless?(request)

    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ') && NativeApiAuth.supported_token?(authorization.delete_prefix('Bearer '))
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return false if Chewy.enabled? || Mastodon::Feature.fasp_enabled? || !HomeTimelineDatabase.direct_available?
    return false if request.respond_to?(:path_parameters) && (request.path_parameters[:status_id] != id || request.request_parameters.any?)

    true
  end

  def bodyless?(request)
    return false unless [nil, '', '0'].include?(request.get_header('CONTENT_LENGTH')) && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    # Don't consume input (including chunked bodies decoded by the server).
    input = request.get_header('rack.input')
    input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))
  end
  private_class_method :bodyless?

  def find_bookmark(account_id, status_id)
    HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
      [BookmarkRepository.find(account_id:, status_id:, db:)]
    end
  end

  def preload_status(bookmark)
    # Keep the bookmark and its kept status as separate reads; a miss still
    # uses Status.find and stock show? at the controller's original boundary.
    return unless Status.table_name == 'statuses' && Status.primary_key == 'id' && Status.discard_column == :deleted_at
    return if Status.current_scope || Status.global_current_scope || !Status.default_scopes.one?

    result = HomeTimelineDatabase.read_status_creation(Status) do |db|
      [NativeStatusCreationQueries::RequestedQuoteStatus.call(db, id: bookmark.status_id)]
    end
    return unless result

    row = result.first
    bookmark.status = (row && Qsql::Rails.instantiate(Status, row))
  end
end
