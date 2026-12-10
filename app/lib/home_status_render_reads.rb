# frozen_string_literal: true

# These reads belong to serialization, not feed selection or bearer auth.
module HomeStatusRenderReads
  EVERYONE_KEY = :home_render_everyone
  MISSING = Object.new.freeze
  private_constant :EVERYONE_KEY, :MISSING

  def self.following?(account, other_account)
    return yield unless account.persisted? && other_account.is_a?(Account) && other_account.persisted?
    return yield if Follow.current_scope || Follow.global_current_scope || Follow.default_scopes?

    account_id = account.id
    target_account_id = other_account.id
    cached(Follow, [:home_render_follow, account_id, target_account_id]) do
      with(connection_owner: Follow) do |db|
        HomeStatusPageQueries::Follows.call(db, account_id:, target_account_id:) || MISSING
      end
    end != MISSING
  end

  def self.everyone_role
    return UserRole.everyone if UserRole.current_scope || UserRole.global_current_scope || UserRole.default_scopes?

    if block_given?
      row = yield
      return UserRole.instantiate(row.to_h.stringify_keys) if row

      return
    end

    row = cached(UserRole, EVERYONE_KEY) do
      with(connection_owner: UserRole) do |db|
        NativeApiAuthQueries::FindEveryone.call(db, id: UserRole::EVERYONE_ROLE_ID) || MISSING
      end
    end
    # Do not use the auth bootstrap insert here: keep validations, callbacks,
    # read-only errors and the stock create race after this render-time miss.
    return UserRole.create_everyone! if row.equal?(MISSING)

    UserRole.instantiate(row.to_h.stringify_keys)
  end

  # A create may still hold its Rails writer lease after dispatch. Keep that
  # lease, rather than selecting a Home reader on a different connection.
  def self.quote_create_connection?(model)
    return false unless ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
    return false unless model.current_role == :writing && !model.current_preventing_writes && model.current_shard == :default

    pool = model.connection_pool
    pool.equal?(ApplicationRecord.connection_pool) && !pool.active_connection&.transaction_open?
  end

  def self.read_quote_create(model)
    return unless quote_create_connection?(model)

    # The exact Rails query-cache caller already selected the lease. Don't
    # reconnect or borrow a separate Home session to execute its miss.
    connection = model.connection_pool.active_connection
    return unless connection && !connection.instance_variable_get(:@raw_connection)&.finished?

    Qsql.source.with(connection_owner: model) do |db|
      next unless idle?(db.pg)

      begin
        yield db
      rescue Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
        raise unless idle?(db.pg)

        nil
      end
    end
  rescue PG::Error => e
    raise connection.send(:translate_exception_class, e, nil, [])
  end

  def self.idle?(pg)
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
  end
  private_class_method :idle?

  def self.with(connection_owner:, &block)
    pool = connection_owner.connection_pool
    if pool.equal?(ApplicationRecord.connection_pool) && connection_owner.current_shard == :default && !pool.active_connection&.transaction_open?
      HomeTimelineDatabase.with(connection_owner:, &block)
    else
      pool.with_connection(prevent_permanent_checkout: true) { Qsql.source.with(connection_owner:, &block) }
    end
  end

  def self.cached(model, key, &block)
    # Use the rendering role's Rails query cache without checking out an
    # adapter. This also honors uncached blocks and write invalidation.
    model.connection_pool.query_cache.compute_if_absent(key, &block)
  end
  private_class_method :cached
end
