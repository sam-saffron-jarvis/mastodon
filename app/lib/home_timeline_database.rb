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

  def unleased_status_creation_reader_available?(model)
    return true if ar_free?
    return false unless direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless model.current_role == :writing && !model.current_preventing_writes && model.current_shard == :default

    pool = model.connection_pool
    pool.equal?(ApplicationRecord.connection_pool) && primary_config?(pool.db_config) && !pool.active_connection?
  end
  private_class_method :unleased_status_creation_reader_available?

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
