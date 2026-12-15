# frozen_string_literal: true

# The home timeline's typed production reads do not need a Rails adapter.
# Tests and development retain the usual transaction and reload behavior.
module HomeTimelineDatabase
  module_function

  def ar_free?
    Mastodon::QsqlRuntime.ar_free?
  end

  def direct_available?
    return true if ar_free?

    Rails.env.production? && !Qsql.direct_source.nil?
  end

  def configure_sidecar!(app)
    @write_grants = app.config.x.qsql_direct_write_grants
    @primary_config = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: 'primary', include_hidden: true) unless ar_free?
  end

  def with(connection_owner: Status, &block)
    source = ar_free? ? Qsql.source : (direct_available? ? Qsql.direct_source : Qsql.source)
    owner = ar_free? ? connection_owner : ar_connection_owner(connection_owner)
    source.with(connection_owner: owner, &block)
  end

  def track_last_use(...)
    with_write(:token_tracking, Doorkeeper::AccessToken) { |db| NativeApiAuthQueries::TrackLastUse.call(db, ...) }
  end

  def insert_everyone(...)
    with_write(:everyone_role, UserRole) { |db| NativeApiAuthQueries::InsertEveryone.call(db, ...) }
  end

  def with_status_creation_writer(&block)
    unless ar_free? || (direct_available? && ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes)
      raise Mastodon::Persistence::ReadOnlyError, 'status creation requires the direct writer'
    end

    with_write(:status_creation, Status, &block)
  end

  def read_status_creation(model)
    return unless status_creation_reader_available?(model)

    with(connection_owner: model) do |db|
      yield db
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      nil
    end
  end

  def status_creation_reader_available?(model)
    return true if ar_free?
    return false unless unleased_status_creation_reader_available?(model)

    pool = model.connection_pool
    # A dispatch hook can borrow and return a Rails lease before rendering. If
    # it populated the request's query cache, do not bypass Rails' snapshot.
    !pool.query_cache_enabled || pool.query_cache.empty?
  end

  def default_quote_creation_enabled?
    Rails.env.production? && ENV.fetch('QSQL_QUOTE_DEFAULT_WRITE', '1') == '1' &&
      !Rails.application.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1'
  end

  def default_quote_creation_available?
    default_quote_creation_enabled? && standalone_primary_writer_available? && writes_validated_source?
  end

  def writes_validated_source?
    ar_free? ? Qsql.source.writes_validated? : Qsql.direct_source.writes_validated?
  end

  def quote_application_reader_available?
    # This read uses the stock association's query-cache key and result.
    unleased_status_creation_reader_available?(Doorkeeper::Application)
  end

  def quote_render_reader_available?(model)
    unleased_status_creation_reader_available?(model)
  end

  def quote_tag_reader_available?
    # The exact HABTM cache key is checked by the quote reconciler.
    unleased_status_creation_reader_available?(Tag)
  end

  def quote_setting_reader_available?
    # String-key Setting already uses a named qsql SELECT, not the Rails
    # SQL cache. An unrelated cached quote predicate cannot affect its result.
    unleased_status_creation_reader_available?(Setting)
  end

  def unleased_status_creation_reader_available?(model)
    return true if ar_free?
    return false unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless model.current_role == :writing && !model.current_preventing_writes && model.current_shard == :default

    pool = model.connection_pool
    pool.equal?(ApplicationRecord.connection_pool) && primary_config?(pool.db_config) && !pool.active_connection?
  end
  private_class_method :unleased_status_creation_reader_available?

  def status_photo_creation_writer_available?
    standalone_primary_writer_available?
  end

  def with_status_photo_creation_writer(&block)
    raise Mastodon::Persistence::ReadOnlyError, 'photo status creation requires the direct writer' unless status_photo_creation_writer_available?

    with_write(:status_photo_creation, Status, &block)
  end

  def scheduled_status_creation_writer_available?
    standalone_primary_writer_available?
  end

  def favourite_creation_writer_available?
    return true if ar_free?

    pool = standalone_primary_pool
    return false unless pool && Status.connection_pool.equal?(pool) && Account.connection_pool.equal?(pool)

    # Stock auth and policy may already have leased the adapter. Only an
    # enclosing transaction or a read-only lease precludes a separate writer.
    connection = pool.active_connection
    !connection&.transaction_open? && !connection&.preventing_writes?
  end

  def follow_creation_writer_available?
    return true if ar_free?
    return false unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes && ApplicationRecord.current_shard == :default

    pool = ApplicationRecord.connection_pool
    return false unless primary_config?(pool.db_config) && pool.equal?(ActiveRecord::Base.connection_pool)
    return false unless [Account, Follow, AccountStat].all? { |model| model.connection_pool.equal?(pool) }

    # These requests can already have a Rails lease for auth and policy reads.
    connection = pool.active_connection
    !connection&.transaction_open? && !connection&.preventing_writes?
  end

  def with_favourite_creation_writer
    raise Mastodon::Persistence::ReadOnlyError, 'favourite creation requires the direct writer' unless favourite_creation_writer_available?

    with_write(:favourite_creation, ApplicationRecord) do |db|
      raise Qsql::Error, 'favourite creation cannot join a direct transaction' unless db.pg.transaction_status == PG::PQTRANS_IDLE

      yield db
    end
  end

  def warm_follow_metadata(qsql)
    @follow_metadata_warmed = false
    return if ar_free?
    return unless Rails.env.production?
    return if qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return unless default_follow_write_enabled? || (ENV['QSQL_WRITE_EXPERIMENT'] == '1' && ENV['QSQL_FOLLOW_READ_EXPERIMENT'] == '1' && ENV['QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT'] == '1')
    # Only a Rails relation can prepare the legacy Arel uniqueness compiler.
    return unless Follow < ActiveRecord::Base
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
  rescue Mastodon::Persistence::ConnectionNotEstablished, Mastodon::Persistence::StatementInvalid => e
    # Optional warmup only. Leave normal lazy Rails discovery available.
    Rails.logger.warn("Standalone follow metadata warmup skipped (#{e.class})")
  end

  def warm_quote_tag_metadata(qsql)
    return if ar_free?
    return unless Rails.env.production? && (ENV['QSQL_WRITE_EXPERIMENT'] == '1' || default_quote_creation_enabled?)
    return if qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

    model = Status._reflect_on_association(:tags).through_reflection.klass
    model.connection_pool.with_connection(prevent_permanent_checkout: true) { model.load_schema }
  rescue Mastodon::Persistence::ConnectionNotEstablished, Mastodon::Persistence::StatementInvalid => e
    Rails.logger.warn("Quote tag metadata warmup skipped (#{e.class})")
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
    raise Mastodon::Persistence::ReadOnlyError, 'follow creation requires the direct writer' unless follow_creation_writer_available?

    with_write(:follow_creation, Follow) do |db|
      raise Qsql::Error, 'follow creation cannot join a direct transaction' unless db.pg.transaction_status == PG::PQTRANS_IDLE

      yield db
    end
  end

  def standalone_primary_writer_available?
    return true if ar_free?

    pool = standalone_primary_pool
    !pool.nil? && !pool.active_connection?
  end

  def standalone_primary_pool
    return unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes && ApplicationRecord.current_shard == :default

    pool = ApplicationRecord.connection_pool
    pool if primary_config?(pool.db_config)
  end
  private_class_method :standalone_primary_writer_available?, :standalone_primary_pool

  def with_bookmark_creation_writer(&block)
    raise Mastodon::Persistence::ReadOnlyError, 'bookmark creation requires the direct writer' unless standalone_primary_writer_available?

    with_write(:bookmark_creation, ApplicationRecord, &block)
  end

  def unbookmark_writer_available?
    return true if ar_free?

    standalone_primary_writer_available? &&
      status_creation_reader_available?(ApplicationRecord) && Qsql.direct_source.writes_validated?
  end

  def with_unbookmark_writer(&block)
    raise Mastodon::Persistence::ReadOnlyError, 'unbookmark requires the direct writer' unless standalone_primary_writer_available?

    with_write(:unbookmark, ApplicationRecord, &block)
  end

  def with_scheduled_status_creation_writer(&block)
    raise Mastodon::Persistence::ReadOnlyError, 'scheduled status creation requires the direct writer' unless scheduled_status_creation_writer_available?

    unless ar_free?
      pool = ApplicationRecord.connection_pool
      ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
    end
    with_write(:scheduled_status_creation, ApplicationRecord, &block)
  end

  def write_grants
    @write_grants || Rails.application.config.x.qsql_direct_write_grants
  end

  def with_write(operation, connection_owner, &block)
    if ar_free?
      raise Mastodon::Persistence::ReadOnlyError, 'direct writes require the writing role' if Mastodon::QsqlRuntime.current_role != :writing

      return Qsql.source.with(connection_owner:, allowed_writes: write_grants.fetch(operation), &block)
    end

    owner = ar_connection_owner(connection_owner)
    return Qsql.source.with(connection_owner: owner, &block) unless direct_available?

    unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes
      raise Mastodon::Persistence::ReadOnlyError, 'direct writes require the Rails writing role'
    end

    Qsql.direct_source.with(connection_owner: owner, allowed_writes: write_grants.fetch(operation), &block)
  end

  # Plain ActiveModel classes are not Active Record connection owners. The
  # Rails-mode qsql source leases through an AR model, so use ApplicationRecord
  # for those callers; AR-free mode ignores the owner on its standalone pool.
  def ar_connection_owner(owner)
    return ApplicationRecord if owner.nil?
    return owner if owner.respond_to?(:lease_connection)
    return owner if defined?(ActiveRecord::Base) && owner.is_a?(Class) && owner < ActiveRecord::Base

    ApplicationRecord
  end
  private_class_method :ar_connection_owner

  def primary_config?(config)
    config == @primary_config
  end
  private_class_method :with_write, :primary_config?
end
