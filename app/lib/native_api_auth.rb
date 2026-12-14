# frozen_string_literal: true

module NativeApiAuth
  TOKEN_METHODS = %i(from_bearer_authorization from_access_token_param from_bearer_param).freeze
  REQUEST_SNAPSHOT = 'mastodon.native_api_auth.snapshot'
  private_constant :REQUEST_SNAPSHOT
  SUGGESTIONS_PATH = '/api/v2/suggestions'
  SUGGESTIONS_QUERY = 'limit=20'
  SUGGESTIONS_TARGET = "#{SUGGESTIONS_PATH}?#{SUGGESTIONS_QUERY}".freeze
  TOKEN_BODY = %r{[A-Za-z0-9._~+/-]+=*}
  TOKEN_PATTERN = /\A#{TOKEN_BODY}\z/
  SUGGESTIONS_AUTHORIZATION = /\ABearer #{TOKEN_BODY}\z/
  HOME_TIMELINE_PATH = '/api/v1/timelines/home'
  GROUPED_NOTIFICATIONS_PATH = '/api/v2/notifications'
  ANNOUNCEMENTS_PATH = '/api/v1/announcements'
  ANNOUNCEMENTS_AUTHORIZATION = /\ABearer #{TOKEN_BODY}\z/
  # Web client encodeURIComponent output: local shortcode, or UTF-8 bytes
  # with an optional ASCII keycap base. Never admit encoded path delimiters.
  ANNOUNCEMENT_REACTION_PATH = %r{\A/api/v1/announcements/([1-9][0-9]{0,18})/reactions/([A-Za-z0-9_]{2,128}|(?:[0-9*]|%23)?(?:%[89A-F][0-9A-F]){2,128})\z}
  private_constant :ANNOUNCEMENT_REACTION_PATH
  CONTEXT_PATH = %r{\A/api/v1/statuses/[0-9]{1,19}/context\z}
  ACCOUNT_SHOW_PREFIX = '/api/v1/accounts/'
  ACCOUNT_SHOW_PATH = %r{\A/api/v1/accounts/[1-9][0-9]{0,18}\z}
  MAX_ACCOUNT_SHOW_PATH = '/api/v1/accounts/9223372036854775807'
  ACCOUNT_LOOKUP_PATH = '/api/v1/accounts/lookup'
  ACCOUNT_LOOKUP_QUERY = /\Aacct=((?:@|%40)?[A-Za-z0-9_][A-Za-z0-9_.-]*(?:(?:@|%40)[A-Za-z0-9][A-Za-z0-9.-]*)?)\z/
  private_constant :ACCOUNT_LOOKUP_PATH, :ACCOUNT_LOOKUP_QUERY
  ACCOUNT_SAFETY_INDEX_PATHS = { '/api/v1/mutes' => 'api/v1/mutes', '/api/v1/blocks' => 'api/v1/blocks' }.freeze
  ACCOUNT_SAFETY_INDEX_QUERY = /\A(?:limit=[1-9][0-9]?(?:&(?:max_id|since_id)=[1-9][0-9]{0,18})?|(?:max_id|since_id)=[1-9][0-9]{0,18})\z/
  private_constant :ACCOUNT_SAFETY_INDEX_PATHS, :ACCOUNT_SAFETY_INDEX_QUERY
  FAVOURITES_INDEX_PATH = '/api/v1/favourites'
  FAVOURITES_INDEX_QUERY = /\A(?:limit=[1-9][0-9]?(?:&(?:max_id|min_id|since_id)=[1-9][0-9]{0,18})?|(?:max_id|min_id|since_id)=[1-9][0-9]{0,18})\z/
  private_constant :FAVOURITES_INDEX_PATH, :FAVOURITES_INDEX_QUERY
  TRENDING_TAGS_PATH = '/api/v1/trends/tags'
  TRENDING_TAGS_QUERY = /\A(?:limit=[1-9][0-9]?(?:&offset=[1-9][0-9]{0,8})?|offset=[1-9][0-9]{0,8})\z/
  private_constant :TRENDING_TAGS_PATH, :TRENDING_TAGS_QUERY
  TRENDING_LINKS_PATH = '/api/v1/trends/links'
  TRENDING_LINKS_QUERY = /\A(?:limit=[1-9][0-9]?(?:&offset=[1-9][0-9]{0,8})?|offset=[1-9][0-9]{0,8})\z/
  private_constant :TRENDING_LINKS_PATH, :TRENDING_LINKS_QUERY
  DIRECTORY_PATH = '/api/v1/directory'
  DIRECTORY_QUERY = /\Aorder=(?:active|new)&local=(?:true|false)(?:&offset=(?:0|[1-9][0-9]{0,8}))?&limit=20\z/
  private_constant :DIRECTORY_PATH, :DIRECTORY_QUERY
  SEARCH_PATH = '/api/v2/search'
  SEARCH_TERM = /[A-Za-z0-9_][A-Za-z0-9_.-]{0,255}/
  SEARCH_TYPE = /(?:accounts|statuses|hashtags)/
  # Exact web shapes: submit, expand, hashtag picker/settings, and compose.
  SEARCH_QUERY = /\A(?:
    q=#{SEARCH_TERM}(?:&type=#{SEARCH_TYPE})?&resolve=(?:true|false)&limit=11 |
    q=#{SEARCH_TERM}&type=#{SEARCH_TYPE}&limit=10(?:&offset=[0-9]{1,9})? |
    q=#{SEARCH_TERM}&type=hashtags(?:&limit=[1-9][0-9]?)? |
    type=hashtags&q=#{SEARCH_TERM}&resolve=false&limit=4&exclude_unreviewed=true
  )\z/x
  private_constant :SEARCH_PATH, :SEARCH_TERM, :SEARCH_TYPE, :SEARCH_QUERY
  ACCOUNT_RELATIONSHIPS_PATH = '/api/v1/accounts/relationships'
  ACCOUNT_FOLLOW_PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/follow\z}
  BEARER_AUTHORIZATION = /\ABearer #{TOKEN_BODY}\z/
  RELATIONSHIP_ID_PARAM = /id(?:\[\]|%5[Bb]%5[Dd])=[1-9][0-9]{0,18}/
  RELATIONSHIPS_QUERY = /\A(?:#{RELATIONSHIP_ID_PARAM}&)*with_suspended=true(?:&#{RELATIONSHIP_ID_PARAM})*\z/
  LONG_RELATIONSHIP_ID = /=([1-9][0-9]{18})(?:&|\z)/
  MAX_RELATIONSHIP_ID = '9223372036854775807'
  ACCOUNT_STATUSES_PATH = %r{\A/api/v1/accounts/[0-9]{1,19}/statuses\z}
  FOLLOW_REQUESTS_PATH = '/api/v1/follow_requests'
  FOLLOW_REQUEST_WRITE_PATH = %r{\A/api/v1/follow_requests/([1-9][0-9]{0,18})/(authorize|reject)\z}
  private_constant :FOLLOW_REQUEST_WRITE_PATH
  FOLLOW_REQUESTS_AUTHORIZATION = /\ABearer #{TOKEN_BODY}\z/
  PUBLIC_TIMELINE_PATH = '/api/v1/timelines/public'
  STATUS_CREATION_PATH = '/api/v1/statuses'
  STATUS_DETAIL_PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/(source|history)\z}
  private_constant :STATUS_DETAIL_PATH
  BOOKMARK_CREATION_PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/bookmark\z}
  BOOKMARK_AUTHORIZATION = /\ABearer #{TOKEN_BODY}\z/
  FAVOURITE_CREATION_PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/favourite\z}
  FAVOURITE_BEARER = /\ABearer #{TOKEN_BODY}\z/
  REBLOG_AUTH_PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/(reblog|unreblog)\z}
  MAX_FAVOURITE_STATUS_ID = '9223372036854775807'
  TAG_TIMELINE_PATH = %r{\A/api/v1/timelines/tag/[^/.]+\z}

  # User#role reads (and can create) the everyone role when role_id is nil;
  # the ordinary association preloader can't represent that special case.
  module PreloadedEveryoneRole
    def role
      return super unless role_id.nil?

      @native_api_auth_everyone_role ||= NativeApiAuth.everyone_role
    end
  end
  # If the owner query didn't see Everyone, defer its creation to the first
  # actual role read and keep later reads on the same writer as stock.
  module StatusCreateEveryoneRole
    def role
      return super unless role_id.nil?

      NativeApiAuth.status_create_everyone_role
    end
  end
  private_constant :PreloadedEveryoneRole, :StatusCreateEveryoneRole

  # Keep model hydration out of middleware: a rejected request only needs
  # bucket IDs. A miss is a snapshot too. Do not expose row data in inspect.
  class Snapshot
    attr_reader :cache

    def initialize(credential, row, cache, path)
      @credential = credential.dup.freeze
      @row = row
      @cache = cache
      @path = path&.dup&.freeze
    end

    def id = @row&.token_attributes&.fetch('id')
    def resource_owner_id = @row&.token_attributes&.fetch('resource_owner_id')
    def missing? = @row.nil?
    def matches?(credential) = @credential == credential
    def matches_path?(path) = @path == path
    def inspect = '#<NativeApiAuth::Snapshot>'
    alias to_s inspect

    # The Rack env may be serialized by request/error-reporting tools. Do not
    # include model attributes, cached data or the credential in that output.
    def as_json(*) = inspect

    def lookup(status_create: false, lazy_everyone: status_create, stock_everyone_fallback: false)
      Lookup.new(@row, load_application: false, direct: true, status_create: lazy_everyone, stock_everyone_fallback:, fresh_owner: true)
    end
  end
  private_constant :Snapshot

  class Lookup
    attr_reader :token

    def initialize(row, load_application:, direct:, status_create: false, stock_everyone_fallback: false, fresh_owner: false)
      @row = row
      @direct = direct
      @status_create = status_create
      @stock_everyone_fallback = stock_everyone_fallback
      @fresh_owner = fresh_owner
      return unless row

      @token = NativeApiAuth.instantiate(Doorkeeper::AccessToken, row.token_attributes)
      if load_application
        NativeApiAuth.preload(@token, :application, NativeApiAuth.instantiate(Doorkeeper::Application, row.application_attributes))
      end
    end

    def complete_local_follow_owner?
      # The follow adapter deliberately leaves Everyone bootstrap on stock.
      # A missing role row therefore isn't a complete owner for this boundary.
      return false unless @direct && @stock_everyone_fallback

      # Do not start an owner read just to choose the last-use implementation.
      row = @fresh_owner ? @follow_owner_row : @row
      return false unless row&.user_attributes && row.account_attributes && row.role_attributes

      row.account_attributes.values_at('domain', 'silenced_at', 'requested_deletion_at', 'suspended_at').all?(&:nil?)
    end

    def owner
      # Stock caches the token SELECT, not the later owner read. An
      # interposed account suspension is visible before authorization.
      return fresh_owner if @fresh_owner

      # Preserve the owner-not-found outcome (including app-only tokens).
      unless @row.user_attributes
        raise Mastodon::Persistence::RecordNotFound if @direct

        return User.find(@token.resource_owner_id)
      end

      return NativeApiAuth.hydrate_status_create_owner(@row) if @status_create

      NativeApiAuth.hydrate_owner(@row, direct: @direct && !@stock_everyone_fallback)
    end

    private

    def fresh_owner
      # A lookup belongs to a single controller token. It may be consulted
      # more than once across callbacks; retain the first controller read.
      @owner ||= if @stock_everyone_fallback
                   NativeApiAuth.request_owner(@token, status_create: false, stock_everyone_fallback: true) { |row| @follow_owner_row = row }
                 else
                   NativeApiAuth.request_owner(@token, status_create: @status_create)
                 end
    end
  end

  module_function

  def instantiate(model, attributes)
    model.instantiate(attributes.except(*model.ignored_columns)) if attributes
  end

  def preload(record, association_name, target)
    association = record.association(association_name)
    association.set_inverse_instance(target) if target
    association.target = target
  end

  def hydrate_owner(row, direct:)
    instantiate(User, row.user_attributes).tap do |user|
      preload(user, :account, instantiate(Account, row.account_attributes))
      role = instantiate(UserRole, row.role_attributes)
      if user.role_id.nil? && (role || direct)
        user.instance_variable_set(:@native_api_auth_everyone_role, role)
        user.extend(PreloadedEveryoneRole)
      elsif user.role_id
        preload(user, :role, role)
      end
      credentials = Array(row.webauthn_credentials).map { |attributes| instantiate(WebauthnCredential, attributes) }
      user.association(:webauthn_credentials).target = credentials
    end
  end

  def status_create_owner_connection?
    return false if Mastodon::QsqlRuntime.ar_free?

    !DatabaseHelper.replica_enabled? && supported_configuration? && unscoped_owner_models?
  end

  def unscoped_owner_models?
    pool = User.connection_pool
    Account.connection_pool.equal?(pool) && UserRole.connection_pool.equal?(pool) && WebauthnCredential.connection_pool.equal?(pool) &&
      [User, Account, UserRole, WebauthnCredential].none? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }
  end
  private_class_method :unscoped_owner_models?

  def request_owner(token, status_create:, stock_everyone_fallback: false)
    id = token.resource_owner_id
    raise Mastodon::Persistence::RecordNotFound unless id
    result = read_request_owner(id)
    return User.find(id) unless result

    row = result.first
    raise Mastodon::Persistence::RecordNotFound unless row

    yield row if block_given?
    status_create ? hydrate_status_create_owner(row) : hydrate_owner(row, direct: !stock_everyone_fallback)
  end

  def bookmark_owner(token)
    id = token.resource_owner_id
    raise Mastodon::Persistence::RecordNotFound unless id

    row = read_request_owner(id)&.first
    # Incomplete owners use stock loading, including its Everyone-role behavior.
    hydrate_owner(row, direct: true) if row&.user_attributes && row.account_attributes && row.role_attributes.present?
  end

  def read_request_owner(id)
    return unless status_create_owner_connection?

    HomeTimelineDatabase.read_status_creation(User) do |db|
      [NativeApiAuthQueries::StatusCreateOwner.call(db, owner_id: id)]
    end
  end
  private_class_method :read_request_owner

  def status_create_owner(token)
    # Keep ordinary Doorkeeper validation and the current request's token.
    # Never populate the user from the earlier Rack throttle lookup.
    row = with_status_create_read(User) do |db|
      NativeApiAuthQueries::StatusCreateOwner.call(db, owner_id: token.resource_owner_id)
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    hydrate_status_create_owner(row)
  end

  def hydrate_status_create_owner(row)
    hydrate_owner(row, direct: false).tap do |user|
      user.extend(StatusCreateEveryoneRole) if user.role_id.nil? && row.role_attributes.nil?
    end
  end

  def status_create_everyone_role
    return UserRole.everyone unless status_create_owner_connection?

    pool = UserRole.connection_pool
    return UserRole.everyone if pool.active_connection&.transaction_open? || UserRole.current_role != :writing || UserRole.current_preventing_writes

    id = UserRole::EVERYONE_ROLE_ID
    if status_create_direct_writer?(UserRole)
      row = HomeTimelineDatabase.with(connection_owner: UserRole) { |db| NativeApiAuthQueries::FindEveryone.call(db, id:) }
      unless row
        ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
        row = HomeTimelineDatabase.insert_everyone(id:, permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION, now: Time.now.utc.floor(6))
      end
      return instantiate(UserRole, row.to_h.stringify_keys)
    end

    row = pool.with_connection(prevent_permanent_checkout: true) do |connection|
      begin
        Qsql.source.with(connection_owner: UserRole) do |db|
          NativeApiAuthQueries::FindEveryone.call(db, id:) || NativeApiAuthQueries::InsertEveryone.call(
            db, id:, permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION, now: Time.now.utc.floor(6)
          )
        end
      rescue PG::Error => e
        raise connection.send(:translate_exception_class, e, nil, [])
      end
    end
    instantiate(UserRole, row.to_h.stringify_keys)
  end

  def status_create_application(token)
    association = token.association(:application)
    model = Doorkeeper::Application
    return token.application if association.loaded? || association.klass != model || model.current_scope || model.default_scopes?
    return token.application if DatabaseHelper.replica_enabled? || !supported_configuration? || !supported_connection?(load_application: true)

    id = token.application_id
    row = with_status_create_read(model) { |db| NativeApiAuthQueries::FindApplication.call(db, id:) } if id
    preload(token, :application, row && instantiate(model, row.to_h.stringify_keys))
  end

  def quote_create_application(token)
    association = token.association(:application)
    return token.application if association.loaded?
    return token.application unless supported_configuration? && supported_connection?(load_application: true)

    # Resolve the application after quote authorization, not from the token's
    # throttle-time row. Use the same snapshot as an ordinary association read.
    result = NativeQuoteApplicationRead.call(association)
    return token.application unless result

    application = if (row = result.indexed_rows.first)
                    model = Doorkeeper::Application
                    types = result.column_types.reject { |key, _| model.attribute_types.key?(key) }
                    model.instantiate(row, types) do |record|
                      association.set_inverse_instance(record)
                      association.set_strict_loading(record)
                    end
                  end
    association.target = application
  end

  def with_status_create_read(model, &block)
    pool = model.connection_pool
    if status_create_direct_writer?(model)
      HomeTimelineDatabase.with(connection_owner: model, &block)
    else
      pool.with_connection(prevent_permanent_checkout: true) { Qsql.source.with(connection_owner: model, &block) }
    end
  end

  def status_create_direct_writer?(model)
    HomeTimelineDatabase.direct_available? && model.current_role == :writing && !model.current_preventing_writes && !model.connection_pool.active_connection?
  end
  private_class_method :with_status_create_read, :status_create_direct_writer?

  def supported_configuration?
    config = Doorkeeper.configuration
    config.access_token_model == Doorkeeper::AccessToken &&
      config.application_model == Doorkeeper::Application &&
      config.access_token_methods == TOKEN_METHODS &&
      config.token_secret_strategy == Doorkeeper::SecretStoring::Plain &&
      !config.token_secret_fallback_strategy && !config.refresh_token_enabled? && !config.polymorphic_resource_owner?
  end

  def supported_connection?(load_application:)
    return false if Mastodon::QsqlRuntime.ar_free?

    pool = ApplicationRecord.connection_pool
    Doorkeeper::AccessToken.connection_pool.equal?(pool) &&
      (!load_application || Doorkeeper::Application.connection_pool.equal?(pool))
  end

  def supported_token?(token)
    token.is_a?(String) && token.ascii_only? && token.bytesize <= 1024 && TOKEN_PATTERN.match?(token)
  end

  def home_request?(request)
    request.get? && request.path_info == HOME_TIMELINE_PATH
  end

  def grouped_notifications_request?(request)
    request.get? && request.path_info == GROUPED_NOTIFICATIONS_PATH
  end

  def announcements_request?(request)
    return false unless request.get? && request.path_info == ANNOUNCEMENTS_PATH
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('HTTP_COOKIE').to_s.empty?
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false if request.get_header('HTTP_X_QSQL_NATIVE') == '1' || request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'

    # Require evidence of the original request target, not just the normalized route.
    original = request.get_header('ORIGINAL_FULLPATH')
    raw = request.get_header('REQUEST_URI')
    return false unless (original || raw) == ANNOUNCEMENTS_PATH && (raw.nil? || raw == ANNOUNCEMENTS_PATH)
    return false unless announcements_bodyless?(request)
    return false if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')

    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.bytesize <= 1_031 && authorization.ascii_only? && ANNOUNCEMENTS_AUTHORIZATION.match?(authorization)
    return false if request.respond_to?(:request_parameters) && (request.request_parameters.any? || request.query_parameters.any?)

    NativeAnnouncements.unscoped?
  end

  def suggestion_dismiss_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/suggestions/') && request.delete? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[%r{\A/api/v1/suggestions/([1-9][0-9]{0,18})\z}, 1]
    return false unless id && (id.size < MAX_RELATIONSHIP_ID.size || id <= MAX_RELATIONSHIP_ID)

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/suggestions', action: 'destroy', id: } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def announcement_dismiss_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/announcements/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[%r{\A/api/v1/announcements/([1-9][0-9]{0,18})/dismiss\z}, 1]
    return false unless id && (id.size < MAX_RELATIONSHIP_ID.size || id <= MAX_RELATIONSHIP_ID)

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/announcements', action: 'dismiss', id: } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def announcement_reaction_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless (request.put? || request.delete?) && path&.start_with?('/api/v1/announcements/') && request.get_header('HTTP_AUTHORIZATION')
    return false unless path.bytesize <= 440 && path.ascii_only? && request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)

    match = ANNOUNCEMENT_REACTION_PATH.match(path)
    return false unless match

    announcement_id = match[1]
    return false if announcement_id.size == MAX_RELATIONSHIP_ID.size && announcement_id > MAX_RELATIONSHIP_ID

    name = URI::DEFAULT_PARSER.unescape(match[2]).force_encoding(Encoding::UTF_8)
    return false unless name.valid_encoding?
    return true unless request.respond_to?(:path_parameters)

    action = request.put? ? 'update' : 'destroy'
    request.path_parameters == { controller: 'api/v1/announcements/reactions', action:, announcement_id:, id: name } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def announcements_bodyless?(request)
    return false unless [nil, '', '0'].include?(request.get_header('CONTENT_LENGTH')) && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    # Puma can remove Transfer-Encoding after decoding. Do not read/rewind a
    # nontrivial input to guess whether the original GET was bodyless.
    input = request.get_header('rack.input')
    input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))
  end
  private_class_method :announcements_bodyless?

  def context_request?(request)
    request.get? && CONTEXT_PATH.match?(request.path_info) && !DatabaseHelper.replica_enabled?
  end

  def account_show_path(request)
    path = request.path_info
    return unless path.ascii_only? && ACCOUNT_SHOW_PATH.match?(path)
    return if path.bytesize == MAX_ACCOUNT_SHOW_PATH.bytesize && path > MAX_ACCOUNT_SHOW_PATH
    return unless request.get? && !request.get_header('rack.methodoverride.original_method')

    # Routing can collapse duplicate slashes and strip a trailing slash.
    # Compare the original path without slicing off a possible query.
    original = request.get_header('ORIGINAL_FULLPATH')
    return if original && original != path && !(original.getbyte(path.bytesize) == '?'.ord && original.start_with?(path))

    path
  end
  private_class_method :account_show_path

  def opt_in_account_show_id(request)
    # The explicit override can ask for JSON, but cannot replace the path ID.
    query = request.get_header('QUERY_STRING')
    return unless query.nil? || query.empty? || query == 'format=json'

    account_show_path(request)&.delete_prefix(ACCOUNT_SHOW_PREFIX)
  end

  def account_show_request?(request)
    query = request.get_header('QUERY_STRING')
    return false if query && !query.empty?

    path = account_show_path(request)
    return false unless path && request.get_header('HTTP_COOKIE').blank?
    length = request.get_header('CONTENT_LENGTH')
    return false unless (length.nil? || length == '' || length == '0') && request.get_header('HTTP_TRANSFER_ENCODING').blank?

    if request.respond_to?(:path_parameters)
      id = request.path_parameters[:id]
      return false unless id.is_a?(String) && path.bytesize == ACCOUNT_SHOW_PREFIX.bytesize + id.bytesize && path.end_with?(id)
      return false if request.request_parameters.any?
    end

    true
  end

  def account_show_connection?
    return false if Mastodon::QsqlRuntime.ar_free?
    return false if DatabaseHelper.replica_enabled? || Account.current_role != :writing || Account.current_preventing_writes

    pool = Account.connection_pool
    ApplicationRecord.connection_pool.equal?(pool) && Doorkeeper::AccessToken.connection_pool.equal?(pool) &&
      !pool.active_connection&.transaction_open? && unscoped_owner_models? &&
      !Doorkeeper::AccessToken.current_scope && !Doorkeeper::AccessToken.default_scopes?
  end

  def account_relationships_request?(request)
    path = request.path_info
    return false unless path == ACCOUNT_RELATIONSHIPS_PATH && request.get?

    query = request.get_header('QUERY_STRING')
    # Match only the browser batch, without reparsing arbitrary Rack params or
    # paying for connection/configuration checks on the ordinary fallback.
    return false unless query && query.bytesize.between?(68, 1_150) && query.ascii_only? && query.count('&').between?(7, 39) && RELATIONSHIPS_QUERY.match?(query)
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization && authorization.bytesize <= 1_031 && authorization.ascii_only? && BEARER_AUTHORIZATION.match?(authorization)
    return false unless request.get_header('HTTP_COOKIE').to_s.empty?
    return false if request.get_header('rack.methodoverride.original_method')

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && (original.getbyte(path.bytesize) != '?'.ord || !original.start_with?(path))

    length = request.get_header('CONTENT_LENGTH')
    return false unless length.nil? || length.empty? || length == '0'
    return false unless request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false if request.respond_to?(:request_parameters) && request.request_parameters.any?

    query.scan(LONG_RELATIONSHIP_ID) { return false if Regexp.last_match(1) > MAX_RELATIONSHIP_ID } if LONG_RELATIONSHIP_ID.match?(query)
    true
  end

  def account_relationships_connection?
    Account.current_shard == :default && account_show_connection?
  end

  def follow_request_write_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/follow_requests/') && request.post? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    match = FOLLOW_REQUEST_WRITE_PATH.match(path)
    return false unless match

    id = match[1]
    return false if id.length == 19 && id > '9223372036854775807'

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/follow_requests', action: match[2], id: } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def follow_requests_request?(request)
    return false unless request.path_info == FOLLOW_REQUESTS_PATH && request.get?
    return false unless ENV.fetch('QSQL_FOLLOW_REQUESTS_EXPERIMENT', '1') == '1'
    # Throttle/routing can normalize the path. Admit only the original URL.
    return false unless request.get_header('ORIGINAL_FULLPATH') == FOLLOW_REQUESTS_PATH && request.script_name.empty?
    return false if request.get_header('rack.methodoverride.original_method')
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_COOKIE').to_s.empty?

    length = request.get_header('CONTENT_LENGTH')
    return false unless (length.nil? || length.empty? || length == '0') && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')

    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization && authorization.bytesize <= 1_031 && authorization.ascii_only? && FOLLOW_REQUESTS_AUTHORIZATION.match?(authorization)
    return false if request.respond_to?(:request_parameters) && (request.request_parameters.any? || request.query_parameters.any?)

    true
  end

  def account_follow_request?(request)
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ')
    return false unless ENV['QSQL_FOLLOW_READ_EXPERIMENT'] == '1' && ENV['QSQL_WRITE_EXPERIMENT'] == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1'
    return false unless authorization.bytesize <= 1_031 && authorization.ascii_only? && BEARER_AUTHORIZATION.match?(authorization)
    return false unless request.post? && !request.get_header('rack.methodoverride.original_method')

    path = request.path_info
    return false unless path.ascii_only?

    id = path[ACCOUNT_FOLLOW_PATH, 1]
    return false unless id
    return false if id.size == MAX_RELATIONSHIP_ID.size && id > MAX_RELATIONSHIP_ID
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_COOKIE').to_s.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path
    return false if request.respond_to?(:path_parameters) && request.path_parameters[:id] != id

    account_relationships_connection? && Account.connection_pool.equal?(ActiveRecord::Base.connection_pool)
  end

  def default_follow_request?(request)
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ')
    return false unless request.get_header('REQUEST_METHOD') == 'POST' && request.path_info.end_with?('/follow')
    # Explicit diagnostics keep their old admission and fallback rules.
    return false if request.get_header('HTTP_X_QSQL_WRITE') || request.get_header('HTTP_X_QSQL_NATIVE_AUTH')
    return false unless authorization.bytesize <= 1_031 && authorization.ascii_only? && BEARER_AUTHORIZATION.match?(authorization)
    return false unless default_follow_transport?(request)

    HomeTimelineDatabase.default_follow_write_available?
  end

  def default_follow_transport?(request)
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_COOKIE HTTP_TRANSFER_ENCODING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }

    path = request.path_info
    return false unless path.ascii_only? && request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path

    id = path[ACCOUNT_FOLLOW_PATH, 1]
    return false unless id && (id.size < MAX_RELATIONSHIP_ID.size || id <= MAX_RELATIONSHIP_ID)
    return false unless default_follow_body?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters[:id] == id && default_follow_options?(request.request_parameters)
  end
  private_class_method :default_follow_transport?

  def default_follow_body?(request)
    length = request.get_header('CONTENT_LENGTH')
    return bodyless_request?(request) if length.nil? || length == '' || length == '0'

    # The browser sends small JSON options. Puma uses a file for decoded
    # chunked bodies, even after replacing their transfer encoding with a length.
    # Inspect only the buffered size; Action Dispatch still owns decoding.
    return false unless length.match?(/\A[1-9][0-9]{0,3}\z/) && length.to_i <= 4096
    input = request.get_header('rack.input')
    input.instance_of?(StringIO) && input.size == length.to_i &&
      request.get_header('CONTENT_TYPE').to_s.match?(/\Aapplication\/json(?:;\s*charset=utf-8)?\z/i)
  end
  private_class_method :default_follow_body?

  def default_follow_options?(options)
    options.all? do |key, value|
      case key
      when 'reblogs', 'notify' then value == true || value == false
      when 'languages' then value.is_a?(Array) && value.all?(String)
      when 'ref' then value.is_a?(String)
      # ParamsWrapper adds an empty account object before the callbacks;
      # actual nested account attributes are not part of this lane.
      when 'account' then value.is_a?(Hash) && value.empty?
      else false
      end
    end
  end
  private_class_method :default_follow_options?

  def suggestions_request?(request)
    return false unless request.path_info == SUGGESTIONS_PATH && request.get? && request.script_name.empty?
    return false unless request.get_header('QUERY_STRING') == SUGGESTIONS_QUERY

    # Throttle and routing can normalize PATH_INFO. Require an exact raw
    # target, including on servers that expose it only as ORIGINAL_FULLPATH.
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == SUGGESTIONS_TARGET
    return false if original && original != SUGGESTIONS_TARGET
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false unless request.get_header('HTTP_COOKIE').to_s.empty? && bodyless_request?(request)
    return false if request.get_header('rack.request.form_hash').present?
    return false if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')

    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.bytesize <= 1_031 && authorization.ascii_only? && SUGGESTIONS_AUTHORIZATION.match?(authorization)
    return false if request.respond_to?(:request_parameters) && (request.request_parameters.any? || request.query_parameters != { 'limit' => '20' })
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

    !Mastodon::Feature.fasp_enabled?
  end

  def account_statuses_request?(request)
    request.get? && ACCOUNT_STATUSES_PATH.match?(request.path_info) && !DatabaseHelper.replica_enabled?
  end

  def public_timeline_request?(request)
    request.get? && request.path_info == PUBLIC_TIMELINE_PATH && !DatabaseHelper.replica_enabled?
  end

  def tag_timeline_request?(request)
    request.get? && TAG_TIMELINE_PATH.match?(request.path_info) && !DatabaseHelper.replica_enabled?
  end

  def status_creation_request?(request)
    request.post? && request.path_info == STATUS_CREATION_PATH && request.get_header('HTTP_AUTHORIZATION').present? &&
      request.get_header('HTTP_COOKIE').blank? && status_create_owner_connection? &&
      !Doorkeeper::AccessToken.current_scope && !Doorkeeper::AccessToken.default_scopes?
  end

  def bookmark_creation_request?(request)
    # Keep anonymous requests on the cheap stock path; there is nothing to
    # classify as a bearer before reaching the experiment or transport checks.
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ')

    return false unless authorization.bytesize <= 1_031 && authorization.ascii_only? && BOOKMARK_AUTHORIZATION.match?(authorization)
    return false unless bookmark_creation_transport?(request)
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

    # The middleware checks the reader before capture. The controller must
    # claim the cache marker before checking for an empty cache again.
    !Chewy.enabled? && !Mastodon::Feature.fasp_enabled? &&
      status_create_owner_connection? && supported_connection?(load_application: true) && User.connection_pool.equal?(ApplicationRecord.connection_pool) &&
      [Doorkeeper::AccessToken, Doorkeeper::Application].none? { |model| model.current_scope || model.default_scopes? }
  end

  def bookmark_creation_transport?(request)
    return false unless request.get_header('REQUEST_METHOD') == 'POST' && request.get_header('HTTP_COOKIE').to_s.empty?
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false unless request.get_header('SCRIPT_NAME').to_s.empty? && request.get_header('QUERY_STRING').to_s.empty?

    path = request.path_info
    # Routing can normalize PATH_INFO; a missing raw target cannot prove that
    # the caller sent the canonical path (or that it didn't end in '?').
    return false unless request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path

    id = path[BOOKMARK_CREATION_PATH, 1]
    return false unless id && id.to_i < (2**63) && bodyless_request?(request)

    return true unless request.respond_to?(:path_parameters)

    request.path_parameters[:status_id] == id && request.request_parameters.empty?
  end
  private_class_method :bookmark_creation_transport?

  def bodyless_request?(request)
    length = request.get_header('CONTENT_LENGTH')
    return false unless (length.nil? || length == '' || length == '0') && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    # Don't read or rewind arbitrary input to prove it is empty. Puma strips
    # Transfer-Encoding after decoding, so Content-Length: 0 alone doesn't
    # distinguish its empty body (NullIO) from a decoded chunked Tempfile.
    input = request.get_header('rack.input')
    input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))
  end
  private_class_method :bodyless_request?

  def followed_tags_request?(request)
    path = '/api/v1/followed_tags'
    return false unless request.path_info == path && request.get? && request.script_name.empty? && request.query_string.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters.empty? && (request.path_parameters.keys - %i(controller action)).empty?
  end

  def account_lookup_request?(request)
    return false unless request.get_header('PATH_INFO') == ACCOUNT_LOOKUP_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless request.get_header('SCRIPT_NAME').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    query = request.get_header('QUERY_STRING')
    return false unless query && query.bytesize <= 512 && query.ascii_only? && ACCOUNT_LOOKUP_QUERY.match?(query)

    target = "#{ACCOUNT_LOOKUP_PATH}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/accounts/lookup', action: 'show' } &&
      request.request_parameters.empty? && request.query_parameters == { 'acct' => query.delete_prefix('acct=').gsub('%40', '@') }
  end

  def account_safety_index_request?(request)
    path = request.get_header('PATH_INFO')
    controller = ACCOUNT_SAFETY_INDEX_PATHS[path]
    return false unless controller && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= 38 && query.ascii_only? && ACCOUNT_SAFETY_INDEX_QUERY.match?(query))

    target = query.empty? ? path : "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)

    options = query.split('&').to_h { |pair| pair.split('=', 2) }
    return false if options.values.any? { |value| value.to_i >= 2**63 }
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller:, action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options
  end

  def favourites_index_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path == FAVOURITES_INDEX_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= 38 && query.ascii_only? && FAVOURITES_INDEX_QUERY.match?(query))

    target = query.empty? ? path : "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)

    options = query.split('&').to_h { |pair| pair.split('=', 2) }
    return false if options.values.any? { |value| value.to_i >= 2**63 }
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/favourites', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options
  end

  def trending_tags_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path == TRENDING_TAGS_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= 25 && query.ascii_only? && TRENDING_TAGS_QUERY.match?(query))

    target = query.empty? ? path : "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)

    options = query.split('&').to_h { |pair| pair.split('=', 2) }
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/trends/tags', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options
  end

  def trending_links_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path == TRENDING_LINKS_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.bytesize <= 25 && query.ascii_only? && TRENDING_LINKS_QUERY.match?(query))

    target = query.empty? ? path : "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)

    options = query.split('&').to_h { |pair| pair.split('=', 2) }
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/trends/links', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options
  end

  def directory_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path == DIRECTORY_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.bytesize <= 48 && query.ascii_only? && DIRECTORY_QUERY.match?(query)

    target = "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)

    options = query.split('&').to_h { |pair| pair.split('=', 2) }
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/directories', action: 'show' } &&
      request.request_parameters.empty? && request.query_parameters == options
  end

  def search_request?(request)
    return false unless request.get_header('PATH_INFO') == SEARCH_PATH && request.get_header('HTTP_AUTHORIZATION') && request.get?
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING HTTP_MASTODON_ASYNC_REFRESH_ID).all? { |key| request.get_header(key).to_s.empty? }

    query = request.get_header('QUERY_STRING')
    return false unless query && query.bytesize <= 384 && query.ascii_only? && SEARCH_QUERY.match?(query)

    target = "#{SEARCH_PATH}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (request.get_header('REQUEST_URI') || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request) && !Mastodon::Feature.fasp_enabled?
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v2/search', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == query.split('&').to_h { |pair| pair.split('=', 2) }
  end

  def status_detail_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/statuses/') && path.end_with?('/source', '/history') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    match = STATUS_DETAIL_PATH.match(path)
    return false unless match

    id = match[1]
    return false if id.size == MAX_RELATIONSHIP_ID.size && id > MAX_RELATIONSHIP_ID
    return false unless canonical_empty_get?(request, path, route_keys: [:status_id])

    return true unless request.respond_to?(:path_parameters)

    controller = match[2] == 'source' ? 'api/v1/statuses/sources' : 'api/v1/statuses/histories'
    request.path_parameters == { controller:, action: 'show', status_id: id }
  end

  def poll_show_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/polls/') && request.get? && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[%r{\A/api/v1/polls/([1-9][0-9]{0,18})\z}, 1]
    return false unless id && id.to_i < 2**63 && canonical_empty_get?(request, path, route_keys: [:id])

    !request.respond_to?(:path_parameters) || request.path_parameters == { controller: 'api/v1/polls', action: 'show', id: }
  end

  def filters_index_request?(request)
    path = '/api/v2/filters'
    return false unless request.get_header('PATH_INFO') == path && request.get_header('HTTP_AUTHORIZATION')
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?
    return false unless canonical_empty_get?(request, path)

    !request.respond_to?(:path_parameters) || request.path_parameters == { controller: 'api/v2/filters', action: 'index' }
  end

  def featured_tag_suggestions_request?(request)
    path = '/api/v1/featured_tags/suggestions'
    return false unless request.get_header('PATH_INFO') == path && request.get_header('HTTP_AUTHORIZATION')
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?
    return false unless canonical_empty_get?(request, path)

    !request.respond_to?(:path_parameters) || request.path_parameters == { controller: 'api/v1/featured_tags/suggestions', action: 'index' }
  end

  def profile_read_request?(request)
    path = '/api/v1/profile'
    return false unless request.get_header('PATH_INFO') == path && request.get_header('HTTP_AUTHORIZATION')
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?
    return false unless canonical_empty_get?(request, path)

    !request.respond_to?(:path_parameters) || request.path_parameters == { controller: 'api/v1/profiles', action: 'show' }
  end

  def lists_index_request?(request)
    canonical_empty_get?(request, '/api/v1/lists')
  end

  def list_member_request?(request)
    path = request.get_header('PATH_INFO')
    return false unless path&.start_with?('/api/v1/lists/') && (request.get? || request.delete?) && request.get_header('HTTP_AUTHORIZATION') && path.ascii_only?
    return false unless request.get_header('QUERY_STRING').to_s.empty?
    return false unless request.get_header('HTTP_CONTENT_ENCODING').to_s.empty? && request.get_header('CONTENT_ENCODING').to_s.empty?

    id = path[%r{\A/api/v1/lists/([1-9][0-9]{0,18})\z}, 1]
    return false unless id && (id.size < MAX_RELATIONSHIP_ID.size || id <= MAX_RELATIONSHIP_ID)
    return false unless request.get_header('SCRIPT_NAME').to_s.empty?

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    action = request.get? ? 'show' : 'destroy'
    request.path_parameters == { controller: 'api/v1/lists', action:, id: } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def notifications_marker_request?(request)
    path = '/api/v1/markers'
    query = request.query_string
    return false unless request.path_info == path && request.get? && request.script_name.empty?
    return false unless query == 'timeline%5B%5D=notifications' || query == 'timeline[]=notifications'

    target = "#{path}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters == { 'timeline' => ['notifications'] }
  end

  def tag_show_request?(request)
    path = request.path_info
    return false unless request.get? && path.start_with?('/api/v1/tags/')
    return false unless request.get_header('HTTP_AUTHORIZATION')

    name = path[%r{\A/api/v1/tags/([A-Za-z0-9_]{1,100})\z}, 1]
    return false unless name && Tag::HASHTAG_NAME_RE.match?(name)
    return false unless canonical_empty_get?(request, path, route_keys: [:id])

    !request.respond_to?(:path_parameters) || request.path_parameters[:id] == name
  end

  def translation_languages_request?(request)
    request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_AUTHORIZATION') &&
      canonical_empty_get?(request, '/api/v1/instance/translation_languages')
  end

  def grouped_unread_request?(request)
    return false unless request.get_header('PATH_INFO') == '/api/v2/notifications/unread_count'
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_AUTHORIZATION')
    return false if request.get_header('HTTP_CONTENT_ENCODING') || request.get_header('CONTENT_ENCODING')

    canonical_empty_get?(request, '/api/v2/notifications/unread_count')
  end

  def instance_request?(request)
    return false unless request.get_header('PATH_INFO') == '/api/v2/instance'
    return false unless request.get_header('QUERY_STRING').to_s.empty? && request.get_header('HTTP_AUTHORIZATION')

    canonical_empty_get?(request, '/api/v2/instance') && !Rails.configuration.x.mastodon.limited_federation_mode
  end

  def status_pin_request?(request)
    return false unless request.get_header('HTTP_AUTHORIZATION') && request.post?
    return false if request.get_header('HTTP_X_QSQL_WRITE') == '1'

    path = request.get_header('PATH_INFO')
    return false unless path&.ascii_only?

    match = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/(un)?pin\z}.match(path)
    return false unless match && match[1].to_i < 2**63
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    id = match[1]
    action = match[2] ? 'destroy' : 'create'
    request.path_parameters.values_at(:status_id, :action) == [id, action] &&
      request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['status_id'] == id
  end

  def notification_clear_request?(request)
    path = request.get_header('PATH_INFO')
    case path
    when '/api/v1/notifications/clear' then controller = 'api/v1/notifications'
    when '/api/v2/notifications/clear' then controller = 'api/v2/notifications'
    else return false
    end
    return false unless request.get_header('HTTP_AUTHORIZATION') && request.post?
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |key| request.get_header(key).to_s.empty? }
    return false if request.get_header('HTTP_X_QSQL_WRITE') == '1'

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller:, action: 'clear' } &&
      request.request_parameters.empty? && request.query_parameters.empty?
  end

  def canonical_empty_get?(request, path, route_keys: [])
    return false unless request.path_info == path && request.get? && request.script_name.empty? && request.query_string.empty?

    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == path && (original.nil? || original == path)
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters.empty? && (request.path_parameters.keys - (%i(controller action) + route_keys)).empty?
  end

  def canonical_read_bearer?(request)
    canonical_bodyless_bearer?(request)
  end

  def canonical_bodyless_bearer?(request)
    request.get_header('HTTP_COOKIE').to_s.empty? && bodyless_request?(request) && canonical_bearer_headers?(request)
  end

  def canonical_json_bearer?(request)
    return false if request.get_header('CONTENT_LENGTH').to_i.zero? || request.get_header('HTTP_TRANSFER_ENCODING').present?
    # Action Dispatch caches the raw body when wrapping decoded parameters.
    return false if !request.respond_to?(:path_parameters) && request.get_header('RAW_POST_DATA').present?

    request.get_header('HTTP_COOKIE').to_s.empty? && default_follow_body?(request) && canonical_bearer_headers?(request)
  end

  def canonical_bearer_headers?(request)
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false if request.get_header('X-HTTP_AUTHORIZATION') || request.get_header('X_HTTP_AUTHORIZATION') || request.get_header('REDIRECT_X_HTTP_AUTHORIZATION')
    return false if request.get_header('HTTP_X_QSQL_NATIVE') == '1' || request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'

    authorization = request.get_header('HTTP_AUTHORIZATION')
    authorization.is_a?(String) && authorization.bytesize <= 1_031 && authorization.ascii_only? && BEARER_AUTHORIZATION.match?(authorization)
  end
  private_class_method :canonical_bearer_headers?

  def reblog_auth_request?(request)
    return false unless request.post?
    return false unless request.get_header('HTTP_AUTHORIZATION')

    path = request.path_info
    return false unless path.ascii_only? && request.get_header('REQUEST_URI') == path

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path

    match = REBLOG_AUTH_PATH.match(path)
    return false unless match && match[1].to_i < (2**63)
    mode = ENV['QSQL_REBLOG_AUTH_EXPERIMENT']
    return false unless (mode.nil? && HomeTimelineDatabase.direct_available?) || (mode == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1')
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }
    return false unless canonical_bodyless_bearer?(request)
    return true unless request.respond_to?(:path_parameters)

    action = match[2] == 'reblog' ? 'create' : 'destroy'
    request.path_parameters.values_at(:status_id, :action) == [match[1], action] && request.request_parameters.empty? && request.query_parameters.empty?
  end

  def favourite_creation_request?(request)
    # Decline anonymous requests before any route parsing or DB checks.
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ')

    path = request.path_info
    return false unless request.post? && path.end_with?('/favourite')
    mode = ENV['QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT']
    return false unless mode.nil? || (mode == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1')
    return false unless authorization.bytesize <= 1_031 && authorization.ascii_only? && FAVOURITE_BEARER.match?(authorization)

    query = request.get_header('QUERY_STRING')
    return false unless query.nil? || query.empty?
    return false unless request.get_header('HTTP_COOKIE').to_s.empty? && request.script_name.empty?
    return false if request.get_header('rack.methodoverride.original_method')
    length = request.get_header('CONTENT_LENGTH')
    return false unless (length.nil? || length.empty? || length == '0') && request.get_header('HTTP_TRANSFER_ENCODING').to_s.empty?

    id = path[FAVOURITE_CREATION_PATH, 1] if path.ascii_only?
    return false unless id && (id.bytesize < 19 || id <= MAX_FAVOURITE_STATUS_ID)

    original = request.get_header('ORIGINAL_FULLPATH')
    return false if original && original != path
    return false if request.respond_to?(:path_parameters) && (request.path_parameters[:status_id] != id || request.request_parameters.any?)

    favourite_creation_enabled? && HomeTimelineDatabase.favourite_creation_writer_available?
  end

  def favourite_creation_connection?
    favourite_creation_enabled? && HomeTimelineDatabase.status_creation_reader_available?(Status) &&
      HomeTimelineDatabase.favourite_creation_writer_available?
  end

  def favourite_creation_enabled?
    !Chewy.enabled? && !Rails.application.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1'
  end
  private_class_method :favourite_creation_enabled?

  def capture_request_token(request, credential, path: nil)
    return unless snapshot_available?(request)

    model = Doorkeeper::AccessToken
    cache = model.connection_pool.query_cache
    return unless cache.enabled?

    # Keep an unsupported source on the existing path. In particular, a
    # Rails-owned transaction or populated cache can carry a different snapshot.
    result = HomeTimelineDatabase.read_status_creation(model) do |db|
      [NativeApiAuthQueries::RequestToken.call(db, token: credential)]
    end
    return unless result

    snapshot = Snapshot.new(credential, result.first, cache, path)
    # A private marker in the original store follows the same cache clear,
    # disable and eviction rules as the stock lookup. It holds no SQL result.
    cache.compute_if_absent(snapshot) { snapshot }
    request.set_header(REQUEST_SNAPSHOT, snapshot)
    snapshot
  end

  # A cheap admission check, not a claim on the underlying cache entry.
  def request_snapshot_present?(request)
    request.get_header(REQUEST_SNAPSHOT).instance_of?(Snapshot)
  end

  def request_snapshot(request, path: nil, preserve_cached_rows: false)
    snapshot = request.get_header(REQUEST_SNAPSHOT)
    return unless snapshot.instance_of?(Snapshot) && snapshot.matches_path?(path) && snapshot_available?(request, allow_idle_lease: preserve_cached_rows)

    cache = Doorkeeper::AccessToken.connection_pool.query_cache
    return unless cache.equal?(snapshot.cache) && cache[snapshot].equal?(snapshot)

    # Rack and ActionDispatch don't parse all bodies the same way. Match the
    # controller's own Doorkeeper extraction (including mixed-source rejection)
    # before authorizing from the snapshot; the middleware never authenticates.
    credential = Doorkeeper::OAuth::Token.from_request(request, *TOKEN_METHODS)
    return unless snapshot.matches?(credential)

    # With no other entries we can discard the marker so later independent
    # reads may use the direct pool. If there are other cached SELECTs, leave
    # them intact: suggestions must keep stock's cache view for both lookups.
    if cache.size == 1
      cache.clear
    elsif !preserve_cached_rows
      return
    end
    snapshot
  end

  def snapshot_available?(request, allow_idle_lease: false)
    return false if request.get_header('HTTP_COOKIE').present? || DatabaseHelper.replica_enabled?
    return false unless supported_configuration? && supported_connection?(load_application: true) && unscoped_owner_models?

    [Doorkeeper::AccessToken, Doorkeeper::Application].none? do |model|
      model.current_scope || model.global_current_scope || model.default_scopes? || model.current_role != :writing ||
        model.current_shard != :default || model.current_preventing_writes ||
        (allow_idle_lease ? model.connection_pool.active_connection&.transaction_open? : model.connection_pool.active_connection?)
    end
  end
  private_class_method :snapshot_available?

  def discriminator(token)
    with_direct_connection { |db| NativeApiAuthQueries::Discriminator.call(db, token:) }
  end

  def with_direct_connection(&block)
    if Doorkeeper::AccessToken.connection_pool.active_connection&.transaction_open?
      Qsql.source.with(connection_owner: Doorkeeper::AccessToken, &block)
    else
      HomeTimelineDatabase.with(connection_owner: Doorkeeper::AccessToken, &block)
    end
  end

  def track_last_use(token, request)
    # A separately checked-out production handle cannot join a Rails-owned
    # transaction. Tests and any caller already inside one keep stock effects.
    if Doorkeeper::AccessToken.connection_pool.active_connection&.transaction_open?
      return token.update_last_used(request)
    end

    apply_last_use(token, request) { |**binds| HomeTimelineDatabase.track_last_use(**binds) }
  end

  def track_status_create_last_use(...)
    track_guarded_last_use(...)
  end

  def track_guarded_last_use(token, request)
    model = Doorkeeper::AccessToken
    pool = model.connection_pool
    return token.update_last_used(request) if DatabaseHelper.replica_enabled? || !supported_configuration? || !supported_connection?(load_application: false)
    return token.update_last_used(request) if pool.active_connection&.transaction_open? || model.current_scope || model.default_scopes?
    return token.update_last_used(request) unless token.persisted? && !token.readonly? && !token.has_changes_to_save? && !token.use_refresh_token?

    # Invalidate the Rails query cache as the stock write would before later
    # request reads, even when the update uses the direct writer.
    apply_last_use(token, request, fallback_on_noop: true) do |**binds|
      binds[:last_used_at] = binds.fetch(:last_used_at).getutc.floor(6)
      if status_create_direct_writer?(model)
        ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
        HomeTimelineDatabase.track_last_use(**binds)
      else
        pool.with_connection(prevent_permanent_checkout: true) do
          Qsql.source.with(connection_owner: model) { |db| NativeApiAuthQueries::TrackLastUse.call(db, **binds) }
        end
      end
    end
  end

  def apply_last_use(token, request, fallback_on_noop: false)
    token.assign_attributes(last_used_at: Time.now.utc, last_used_ip: request.remote_ip)
    time_changed = token.will_save_change_to_last_used_at?
    ip_changed = token.will_save_change_to_last_used_ip?
    return token.save if fallback_on_noop && !time_changed && !ip_changed
    return unless time_changed || ip_changed

    ip = token.last_used_ip
    row = yield(id: token.id, token: token.token, last_used_at: token.last_used_at,
                last_used_ip: ip && "#{ip}/#{ip.prefix}", time_changed:, ip_changed:)
    return unless row

    token.changes_applied
    token.push_to_streaming_api
  end
  private_class_method :apply_last_use

  def everyone_role
    return UserRole.everyone if UserRole.connection_pool&.active_connection&.transaction_open?

    id = UserRole::EVERYONE_ROLE_ID
    row = HomeTimelineDatabase.with(connection_owner: UserRole) { |db| NativeApiAuthQueries::FindEveryone.call(db, id:) }
    row ||= HomeTimelineDatabase.insert_everyone(id:, permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION, now: Time.now.utc)
    UserRole.instantiate(row.to_h.stringify_keys)
  end

  def lookup(token, load_application:, direct: false, status_create: false, stock_everyone_fallback: false)
    row = if direct
            with_direct_connection { |db| NativeApiAuthQueries::Lookup.call(db, token:, load_application:) }
          else
            Qsql.source.with(connection_owner: ApplicationRecord) do |db|
              NativeApiAuthQueries::Lookup.call(db, token:, load_application:)
            end
          end
    Lookup.new(row, load_application:, direct:, status_create:, stock_everyone_fallback:)
  end
end
