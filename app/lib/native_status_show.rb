# frozen_string_literal: true

# The ordinary browser singleton, not the explicit native JSON experiment.
# Authorization callbacks and the REST serializer stay in charge.
module NativeStatusShow
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})\z}
  private_constant :PATH

  def self.request_id(request, anonymous: false)
    authorization = request.get_header('HTTP_AUTHORIZATION')
    if anonymous
      return unless authorization.nil?
      return if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')
    else
      return unless authorization&.start_with?('Bearer ')
    end
    return unless request.get?

    path = request.path_info
    id = path[PATH, 1] if path.ascii_only?
    return unless id && id.to_i < 2**63 && request.script_name.empty?
    return unless anonymous || NativeApiAuth.supported_token?(authorization.delete_prefix('Bearer '))
    return if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return if request.get_header('HTTP_X_QSQL_NATIVE') == '1' || request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'
    return unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_COOKIE').to_s.empty?
    return unless bodyless?(request)

    original = request.get_header('ORIGINAL_FULLPATH')
    target = request.get_header('REQUEST_URI')
    return if (original && original != path) || (target && target != path)

    if request.respond_to?(:path_parameters)
      return unless request.path_parameters[:id] == id && request.query_parameters.empty? && request.request_parameters.empty?
      return if request.parameters.any? { |key, _| key != 'controller' && key != 'action' && key != 'id' }
    end

    id.to_i
  end

  def self.bodyless?(request)
    length = request.get_header('CONTENT_LENGTH')
    return false unless [nil, '', '0'].include?(length) && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    # Use the same empty-input evidence as canonical bookmark creation. Do
    # not read a body just to decide if the fast path is eligible.
    input = request.get_header('rack.input')
    input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))
  end
  private_class_method :bodyless?

  def self.connection?
    return false unless status_connection?

    pool = Status.connection_pool
    # Check the status graph only when we are going to read it, not while
    # throttling or authorizing a request which might never reach the action.
    [Account, AccountStat, AccountDomainBlock, Block, Conversation, CustomEmoji, Doorkeeper::Application, Follow, MediaAttachment,
     Mention, Poll, PreviewCardsStatus, Quote, StatusPin, StatusStat, Tag, TaggedObject, User, UserRole].all? do |model|
      unscoped_on_pool?(model, pool)
    end
  end

  def self.status_connection?
    HomeTimelineDatabase.status_creation_reader_available?(Status) && !Status.current_scope && !Status.global_current_scope &&
      Status.scope_for_association.values == Status.unscoped.recent.kept.values
  end
  private_class_method :status_connection?

  def self.unscoped_on_pool?(model, pool)
    model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
  end
  private_class_method :unscoped_on_pool?

  def self.load(id, viewer)
    read = HomeTimelineDatabase.read_status_creation(Status) do |db|
      [NativeStatusContextQueries::RootStatus.call(db, id:, viewer_id: viewer&.id, viewer_domain: viewer&.domain)]
    end
    return unless read

    row = read.first
    return :missing unless row&.allowed
    return if row.reblog_of_id || !Status.visibilities.value?(row.visibility)

    status = Status.instantiate(row.to_h.stringify_keys.except('allowed'))
    return unless HomeStatusPage.preload_singleton(status) { |payload| supported_payload?(payload) }
    return if status.account.nil? || status.account.unavailable? || status.account.moved?

    [status, viewer && NativeWriteStatusRelationships.new(status, viewer, preloaded_render: true)]
  rescue NativeWriteStatusRelationships::ReadError
    nil
  end

  def self.supported_payload?(payload)
    # Leave graphs and unordered multi-tag payloads to the stock singleton.
    !payload.quote && !payload.card_link && !payload.tagged_objects && Array(payload.tags).size <= 1
  end
  private_class_method :supported_payload?
end
