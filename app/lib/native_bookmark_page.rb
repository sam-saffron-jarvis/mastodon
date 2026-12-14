# frozen_string_literal: true

# Only the canonical first page; cursor and unsupported pages retain the
# BookmarkRepository and REST serializer path.
module NativeBookmarkPage
  PATH = '/api/v1/bookmarks'
  AUTHORIZATION = /\ABearer #{NativeApiAuth::TOKEN_BODY}\z/
  private_constant :PATH, :AUTHORIZATION

  def self.request?(request)
    return false unless request.path_info == PATH && request.get?

    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.bytesize <= 1_031 && authorization.ascii_only? && AUTHORIZATION.match?(authorization)
    return false unless request.script_name.empty? && request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_COOKIE').to_s.empty?
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false if request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'

    original = request.get_header('ORIGINAL_FULLPATH')
    target = request.get_header('REQUEST_URI')
    return false if (original && original != PATH) || (target && target != PATH)
    return false unless bodyless?(request)

    return true unless request.respond_to?(:path_parameters)

    request.query_parameters.empty? && request.request_parameters.empty? && request.parameters.size == 2
  end

  def self.bodyless?(request)
    length = request.get_header('CONTENT_LENGTH')
    return false unless (length.nil? || length == '' || length == '0') && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    # Puma can strip Transfer-Encoding. Only admit known empty input without
    # consuming a body or relying on Content-Length alone.
    input = request.get_header('rack.input')
    input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))
  end
  private_class_method :bodyless?

  def self.connection?
    return false unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    return false unless HomeTimelineDatabase.status_creation_reader_available?(Status) && NativeApiAuth.account_show_connection?
    return false if Status.current_scope || Status.global_current_scope || Status.scope_for_association.values != Status.unscoped.recent.kept.values

    pool = Status.connection_pool
    [Account, AccountStat, AccountDomainBlock, Block, CustomEmoji, Doorkeeper::AccessToken, Doorkeeper::Application,
     Follow, MediaAttachment, Mention, Poll, PreviewCard, PreviewCardsStatus, Quote, StatusPin, StatusStat,
     Tag, TaggedObject, User, UserRole, WebauthnCredential].all? do |model|
      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end

  def self.install_default_stat(account)
    # The page preload proved the association missing. Match the default
    # unsaved stat without reopening Rails to build the has_one target.
    association = account.association(:account_stat)
    return unless association.loaded? && association.target.nil?

    stat = AccountStat.new(account:)
    association.target = stat
  end

  def self.load(account_id, limit)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    # Use the existing kept-status join at the stock selection point. The
    # original bookmark IDs, not the hydrated statuses, drive pagination.
    rows = HomeTimelineDatabase.read_status_creation(Status) do |db|
      BookmarkQueries::PageDown.call(db, account_id:, limit:)
    end
    rows&.map do |row|
      BookmarkEntry.new(id: row.bookmark_id, account_id:, status: Status.instantiate(row.to_h.stringify_keys),
                        created_at: row.bookmark_created_at, updated_at: row.bookmark_updated_at)
    end
  end
end
