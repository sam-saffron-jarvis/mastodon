# frozen_string_literal: true

# The home timeline's typed production reads do not need a Rails adapter.
# Tests and development retain the usual transaction and reload behavior.
module HomeTimelineDatabase
  LIBPQ_OPTIONS = PG::Connection.conndefaults.map { |option| option.fetch(:keyword).to_sym }.freeze
  DEFAULT_POOL_SIZE = 2
  class ReadOnlyPolicy
    def check_transaction! = nil

    def check_write!(statement)
      raise ActiveRecord::ReadOnlyError, "#{statement.label}: home timeline reads cannot write"
    end

    def check_write_allowed!(statement) = check_write!(statement)

    # The standalone writers classify the original PG failure, including an
    # unknown COMMIT outcome; keep raw errors for this source.
    def translate_pg_error(error, *) = error
    def translate_error(error) = error
  end

  class HomeWritePolicy < ReadOnlyPolicy
    def initialize(*queries, variants: [])
      @queries = queries.freeze
      @variants = variants.freeze
    end

    def check_write!(statement)
      if ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes
        return if @queries.include?(statement.label.to_s) || (!@variants.empty? && @variants.include?(statement.query.name))
      end

      super
    end
  end

  READ_ONLY = ReadOnlyPolicy.new.freeze
  TOKEN_TRACKING = HomeWritePolicy.new('NativeApiAuthQueries::TrackLastUse').freeze
  EVERYONE_ROLE = HomeWritePolicy.new('NativeApiAuthQueries::InsertEveryone').freeze
  STATUS_CREATION = HomeWritePolicy.new(
    'NativeStatusCreationQueries::InsertRootConversation', 'NativeStatusCreationQueries::InsertStandalonePlainStatus',
    'NativeStatusCreationQueries::InsertStandalonePoll', 'NativeStatusCreationQueries::LinkStandalonePoll',
    'NativeStatusCreationQueries::LinkRootConversation[timestamp]', 'NativeStatusCreationQueries::IncrementAccountStatusCount',
    'NativeStatusCreationQueries::StoreLocalUri', 'NativeStatusCreationQueries::InsertStandalonePlainReply',
    'NativeStatusCreationQueries::InsertParentStatusStat', variants: ['NativeStatusCreationQueries::UpdateParentStatusStat']
  ).freeze
  STATUS_PHOTO_CREATION = HomeWritePolicy.new(
    'NativeStatusCreationQueries::AttachPhoto', 'NativeStatusCreationQueries::AttachPhoto[timestamp]',
    'NativeStatusCreationQueries::InsertRootConversation', 'NativeStatusCreationQueries::InsertStandalonePlainStatus[photo]',
    'NativeStatusCreationQueries::LinkRootConversation[timestamp]', 'NativeStatusCreationQueries::IncrementAccountStatusCount',
    'NativeStatusCreationQueries::StoreLocalUri'
  ).freeze
  SCHEDULED_STATUS_CREATION = HomeWritePolicy.new('NativeScheduledStatusQueries::Insert').freeze
  BOOKMARK_CREATION = HomeWritePolicy.new('BookmarkQueries::Insert').freeze
  FAVOURITE_CREATION = HomeWritePolicy.new('FavouriteQueries::Insert', 'FavouriteQueries::ChangeStat').freeze
  FOLLOW_CREATION = HomeWritePolicy.new('NativeGraphWriteQueries::InsertFollow', 'NativeGraphWriteQueries::IncrementFollowingCount', 'NativeGraphWriteQueries::IncrementFollowersCount').freeze
  private_constant :LIBPQ_OPTIONS, :DEFAULT_POOL_SIZE, :ReadOnlyPolicy, :HomeWritePolicy, :READ_ONLY, :TOKEN_TRACKING, :EVERYONE_ROLE,
                   :STATUS_CREATION, :STATUS_PHOTO_CREATION, :SCHEDULED_STATUS_CREATION, :FOLLOW_CREATION, :BOOKMARK_CREATION, :FAVOURITE_CREATION

  module_function

  def configure(configs, qsql, replica:)
    return unless Rails.env.production?

    primary = configs.configs_for(env_name: Rails.env, name: 'primary', include_hidden: true)
    reader = configs.configs_for(env_name: Rails.env, name: 'replica', include_hidden: true) if replica
    writer = build_pool(primary, qsql)
    @writer_config = primary
    @pools = { writing: writer, reading: reader ? build_pool(reader, qsql) : writer }.freeze
  end

  def direct_available?
    !@pools.nil?
  end

  def with(connection_owner: Status)
    return Qsql.source.with(connection_owner:) { |db| yield db } unless @pools

    @pools.fetch(connection_owner.current_role).with do |db|
      db.policy ||= READ_ONLY
      yield db
    end
  end

  def track_last_use(...)
    with_write(TOKEN_TRACKING, Doorkeeper::AccessToken) { |db| NativeApiAuthQueries::TrackLastUse.call(db, ...) }
  end

  def insert_everyone(...)
    with_write(EVERYONE_ROLE, UserRole) { |db| NativeApiAuthQueries::InsertEveryone.call(db, ...) }
  rescue PG::UniqueViolation => e
    # Match the stock create! error when another request creates the row first.
    raise ActiveRecord::RecordNotUnique.new(e.message)
  end

  def with_status_creation_writer(&block)
    raise ActiveRecord::ReadOnlyError, 'status creation requires the direct writer' unless direct_available? && ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes

    with_write(STATUS_CREATION, Status, &block)
  end

  def read_status_creation(model)
    return unless status_creation_reader_available?(model)

    with(connection_owner: model) do |db|
      begin
        yield db
      rescue Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
        pg = db.pg
        raise if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

        nil
      end
    end
  end

  def status_creation_reader_available?(model)
    return false unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless model.current_role == :writing && !model.current_preventing_writes && model.current_shard == :default

    pool = model.connection_pool
    return false unless pool.equal?(ApplicationRecord.connection_pool) && pool.db_config == @writer_config && !pool.active_connection?

    # A dispatch hook can borrow and return a Rails lease before rendering. If
    # it populated the request's query cache, do not bypass Rails' snapshot.
    !pool.query_cache_enabled || pool.query_cache.empty?
  end

  def status_photo_creation_writer_available?
    standalone_primary_writer_available?
  end

  def with_status_photo_creation_writer(&block)
    raise ActiveRecord::ReadOnlyError, 'photo status creation requires the direct writer' unless status_photo_creation_writer_available?

    with_write(STATUS_PHOTO_CREATION, Status, &block)
  end

  def scheduled_status_creation_writer_available?
    standalone_primary_writer_available?
  end

  def favourite_creation_writer_available?
    pool = standalone_primary_pool
    return false unless pool && Status.connection_pool.equal?(pool) && Account.connection_pool.equal?(pool)

    # Stock auth and policy may already have leased the adapter. Only an
    # enclosing transaction or a read-only lease precludes a separate writer.
    connection = pool.active_connection
    !connection&.transaction_open? && !connection&.preventing_writes?
  end

  def follow_creation_writer_available?
    return false unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes && ApplicationRecord.current_shard == :default

    pool = ApplicationRecord.connection_pool
    return false unless pool.db_config == @writer_config && pool.equal?(ActiveRecord::Base.connection_pool)
    return false unless [Account, Follow, AccountStat].all? { |model| model.connection_pool.equal?(pool) }

    # These requests can already have a Rails lease for auth and policy reads.
    connection = pool.active_connection
    !connection&.transaction_open? && !connection&.preventing_writes?
  end

  def with_favourite_creation_writer
    raise ActiveRecord::ReadOnlyError, 'favourite creation requires the direct writer' unless favourite_creation_writer_available?

    with_write(FAVOURITE_CREATION, ApplicationRecord) do |db|
      raise Qsql::Error, 'favourite creation cannot join a direct transaction' unless db.pg.transaction_status == PG::PQTRANS_IDLE

      yield db
    end
  end

  def warm_follow_metadata(qsql)
    @follow_metadata_warmed = false
    return unless Rails.env.production?
    return if qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return unless default_follow_write_enabled? || (ENV['QSQL_WRITE_EXPERIMENT'] == '1' && ENV['QSQL_FOLLOW_READ_EXPERIMENT'] == '1' && ENV['QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT'] == '1')
    return unless follow_creation_writer_available? && Follow.table_name == 'follows'
    return if Follow.current_scope || Follow.global_current_scope || Follow.default_scopes?

    # Same real Rails metadata as Home, on its boot writer lease when called
    # by the initializer. No association targets or request rows are loaded.
    Follow.connection_pool.with_connection(prevent_permanent_checkout: true) do |connection|
      next unless Follow.table_exists?

      Follow.load_schema
      @follow_metadata_warmed = Follow.primary_key == 'id'
      NativeFollowPairValidation.prepare_unleased(connection) if @follow_metadata_warmed
    end
  rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid => e
    # Optional warmup only. Leave normal lazy Rails discovery available.
    Rails.logger.warn("Standalone follow metadata warmup skipped (#{e.class})")
  end

  def default_follow_write_enabled?
    ENV.fetch('QSQL_FOLLOW_DEFAULT_WRITE', '1') == '1'
  end

  def default_follow_write_available?
    default_follow_write_enabled? && !Rails.application.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1' &&
      follow_metadata_warmed? && NativeFollowPairValidation.unleased_ready?
  end

  def follow_metadata_warmed?
    @follow_metadata_warmed == true && Follow.send(:schema_loaded?) && Follow.primary_key == 'id'
  end

  def with_follow_creation_writer
    raise ActiveRecord::ReadOnlyError, 'follow creation requires the direct writer' unless follow_creation_writer_available?

    with_write(FOLLOW_CREATION, Follow) do |db|
      raise Qsql::Error, 'follow creation cannot join a direct transaction' unless db.pg.transaction_status == PG::PQTRANS_IDLE

      yield db
    end
  end

  def standalone_primary_writer_available?
    pool = standalone_primary_pool
    !pool.nil? && !pool.active_connection?
  end

  def standalone_primary_pool
    return unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes && ApplicationRecord.current_shard == :default

    pool = ApplicationRecord.connection_pool
    pool if pool.db_config == @writer_config
  end
  private_class_method :standalone_primary_writer_available?, :standalone_primary_pool

  def with_bookmark_creation_writer(&block)
    raise ActiveRecord::ReadOnlyError, 'bookmark creation requires the direct writer' unless standalone_primary_writer_available?

    with_write(BOOKMARK_CREATION, ApplicationRecord, &block)
  end

  def with_scheduled_status_creation_writer(&block)
    raise ActiveRecord::ReadOnlyError, 'scheduled status creation requires the direct writer' unless scheduled_status_creation_writer_available?

    pool = ApplicationRecord.connection_pool
    ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
    with_write(SCHEDULED_STATUS_CREATION, ApplicationRecord, &block)
  end

  def with_write(policy, connection_owner)
    with(connection_owner:) do |db|
      return yield db unless @pools

      previous = db.policy
      db.policy = policy
      begin
        yield db
      ensure
        db.policy = previous
      end
    end
  end
  private_class_method :with_write

  def build_pool(config, qsql)
    options = config.configuration_hash
    params = options.slice(*LIBPQ_OPTIONS).compact
    params[:dbname] = options[:database] if options[:database].present?
    params[:user] = options[:username] if options[:username].present?
    prepare = qsql.prepare && ActiveModel::Type::Boolean.new.cast(options[:prepared_statements]) != false
    # These connections are in addition to the web process's existing Rails pool.
    size = [config.pool, DEFAULT_POOL_SIZE].min
    Qsql::Pool.new(size:, checkout_timeout: config.checkout_timeout, prepare:,
                   max_prepared: qsql.max_prepared, pooler: qsql.pooler) do
      connect(params, options)
    end
  end
  private_class_method :build_pool

  def connect(params, options)
    pg = PG.connect(**params)
    pg.set_client_encoding(options[:encoding]) if options[:encoding]
    # Do not set default_transaction_read_only: transaction pooling could
    # return the same server connection to the writer. Guard qsql statements
    # in the caller instead.
    settings = (options[:variables] || {}).except(:timezone).transform_keys(&:to_s)
    settings['TimeZone'] = 'UTC'
    settings['search_path'] = options[:schema_search_path] if options[:schema_search_path]
    settings.each do |key, value|
      pg.exec_params('SELECT set_config($1, $2, false)', [key, value.to_s]).clear unless value == :default || value.nil?
    end
    pg
  rescue Exception
    pg&.finish
    raise
  end
  private_class_method :connect
end
