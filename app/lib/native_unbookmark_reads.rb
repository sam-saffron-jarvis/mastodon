# frozen_string_literal: true

module NativeUnbookmarkReads
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/unbookmark\z}
  private_constant :PATH

  module_function

  # Rack and the controller must agree on the bodyless bearer request.
  def request?(request)
    return false unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    return false unless request.post?
    return false unless request.get_header('HTTP_AUTHORIZATION')

    path = request.path_info
    return false unless path.ascii_only? && request.get_header('REQUEST_URI') == path

    id = path[PATH, 1]
    return false unless id && id.to_i < 2**63

    mode = ENV['QSQL_UNBOOKMARK_EXPERIMENT']
    return false unless mode.nil? || (mode == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1')
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return false if Chewy.enabled? || Mastodon::Feature.fasp_enabled? || !HomeTimelineDatabase.direct_available?

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters.values_at(:status_id, :action) == [id, 'destroy'] &&
      request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['status_id'] == id
  end

  def find_bookmark(account_id, status_id)
    HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
      [BookmarkRepository.find(account_id:, status_id:, db:)]
    end
  end

  def preload_status(bookmark)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    # Keep the bookmark and its kept status as separate reads; a miss still
    # uses Status.find and stock show? at the controller's original boundary.
    return unless ActiveRecord.query_transformers.empty? && !Status.current_scope && !Status.global_current_scope &&
                  Status.scope_for_association.values == Status.unscoped.recent.kept.values

    row = HomeTimelineDatabase.read_status_creation(Status) do |db|
      NativeStatusCreationQueries::RequestedQuoteStatus.call(db, id: bookmark.status_id)
    end
    bookmark.status = NativeApiAuth.instantiate(Status, row.to_h.stringify_keys) if row
  end
end
