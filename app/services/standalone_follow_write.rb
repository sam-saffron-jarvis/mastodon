# frozen_string_literal: true

# Fresh open-local API follows only. A nil result leaves Account#follow! on
# the normal finder/save path; failures after attempting a write propagate.
class StandaloneFollowWrite
  Queries = NativeGraphWriteQueries
  LAZY_SCOPE_AR_VERSION = Gem::Version.new('8.1.4.1')
  private_constant :LAZY_SCOPE_AR_VERSION

  def initialize(actor, target, read_source: nil)
    @actor = actor
    @target = target
    @read_source = read_source
  end

  def supported?
    return false unless HomeTimelineDatabase.follow_creation_writer_available?
    return false unless [Account, Follow, AccountStat].none? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }
    return false unless Follow.table_name == 'follows' && AccountStat.table_name == 'account_stats' && Follow.record_timestamps && AccountStat.record_timestamps
    return false unless [@actor, @target].all? { |account| ordinary_account?(account) }
    return false if @actor.association_cached?(:active_relationships) && @actor.association(:active_relationships).loaded?

    @actor.id != @target.id && !@actor.silenced? && !@target.locked? && !@target.activitypub?
  end

  def inserted?
    @inserted == true
  end

  def find_or_create!(scope, pair)
    # This is a separate finder from FollowService's existence check. A hit
    # is not an insert race and must not re-run create validation or quota.
    existing = if @read_source
                 @read_source.find_pair(scope, pair, @actor, @target) { scope.find_by(pair) }
               else
                 scope.find_by(pair)
               end
    existing || create!(scope.scope_for_create) { scope.find_by!(pair) }
  end

  def find_or_create_without_scope!(create_options, stock_scope)
    return unless @read_source

    result = @read_source.find_direct_pair(@actor, @target)
    return unless result

    result.first || create!(create_options, without_scope: true) { stock_scope.call.find_by!(target_account: @target) }
  end

  private

  def create!(attributes, without_scope: false)
    draft = Follow.new(attributes.stringify_keys.merge('account_id' => @actor.id, 'target_account_id' => @target.id))
    attach_accounts(draft)
    return unless draft.rate_limit? && !draft.bypass_follow_limit? && draft.uri.nil? && !draft.readonly?
    return unless draft.languages.nil? || draft.languages.all? { |language| sql_text?(language) }

    follow = HomeTimelineDatabase.with_follow_creation_writer { |db| persist(db, draft) }
    # Rails recovers a unique-index race with a new finder, not a second
    # insert. If the winner was deleted in the meantime, find_by! raises.
    return yield if follow == :conflict
    return unless follow

    association = @actor.association(:active_relationships)
    if without_scope && ActiveRecord.gem_version == LAZY_SCOPE_AR_VERSION && association.target.empty? && !association.loaded?
      # This guarded unscoped has-many cannot be DISTINCT. Use Rails' actual
      # target and inverse/callback hook without compiling the SQL scope.
      association.send(:replace_on_target, follow, false, replace: false)
    else
      association.add_to_target(follow)
    end
    # Use the actual local model chain: relationship forward/reverse, then
    # recommendations; followers-hash invalidation is a no-op for this pair.
    follow.committed!
    @inserted = true
    follow
  end

  def ordinary_account?(account)
    return false unless account.instance_of?(Account) && account.persisted? && account.local? && !account.readonly? &&
                        !account.marked_for_destruction? && !account.has_changes_to_save?

    stat = account.association(:account_stat).target
    stat.nil? || (stat.instance_of?(AccountStat) && stat.persisted? && !stat.has_changes_to_save? && !stat.readonly? && !stat.marked_for_destruction?)
  end

  def sql_text?(value)
    value.is_a?(String) && value.valid_encoding? && !value.include?("\0")
  end

  def persist(db, draft)
    rate_limiter = draft.rate_limiter(@actor, family: :follows)
    write_started = rate_recorded = commit_pending = committed = false
    validate_before_write = @read_source && NativeFollowPairValidation.can_validate_before_write?(db)
    if validate_before_write
      # Same callback order, but the held direct session is still idle. Its
      # pair SELECT has a statement snapshot, not a write-transaction snapshot.
      raise Mastodon::Persistence::RecordInvalid, draft unless valid_draft?(db, draft, pair_read_db: db)
    end

    follow = db.transaction do
      # Includes the stock create-time follow cap, URI, associations, pair
      # uniqueness and language validation. Keep the actual invalid record.
      # Use the stock Rails query-cache context here; clearing it before
      # validation could reject a race that stock recovers at INSERT.
      raise Mastodon::Persistence::RecordInvalid, draft unless validate_before_write || valid_draft?(db, draft)
      next unless sql_text?(draft.uri)

      clear_query_cache
      write_started = true
      follow = insert(db, draft)
      rate_limiter.record!
      rate_recorded = true
      increment(db, @actor, Queries::IncrementFollowingCount)
      increment(db, @target, Queries::IncrementFollowersCount)
      commit_pending = true
      follow
    end
    committed = true
    follow
  rescue Qsql::TransactionRolledBack
    commit_pending = false # COMMIT replied with ROLLBACK.
    raise
  rescue PG::Error, Mastodon::Persistence::Error => e
    pg_error = e.is_a?(PG::Error) ? e : e.cause
    raise unless pg_error.is_a?(PG::Error)

    commit_pending = false if commit_pending && rejected_commit?(db, pg_error)
    return :conflict if write_started && !commit_pending && pg_error.is_a?(PG::UniqueViolation) && pg_error.result
    raise unless e.equal?(pg_error)

    # Raw PG failures outside qsql's statement/transaction boundary still
    # need the Rails API's persistence error.
    raise Follow.with_connection { |connection| connection.send(:translate_exception_class, pg_error, nil, []) }
  ensure
    clear_query_cache if write_started
    # Before COMMIT is sent the transaction cannot commit. After an unknown
    # outcome, leave the recorded charge alone, don't invalidate, don't retry.
    rate_limiter.rollback! if rate_recorded && !committed && !commit_pending
  end

  def valid_draft?(db, draft, pair_read_db: nil)
    return draft.valid_for_standalone_write? unless @read_source

    reader = ->(account) { @read_source.load_account_stat(db, account) }
    @actor.with_account_stat_reader(reader) { draft.valid_for_standalone_write?(typed_pair: true, pair_read_db:) }
  end

  def rejected_commit?(db, error)
    # An explicit SQL error from a live, idle server can reject COMMIT (e.g.
    # a deferred constraint). A lost acknowledgement cannot tell us that.
    result = error.result
    sqlstate = result&.error_field(PG::Result::PG_DIAG_SQLSTATE)
    sqlstate && !sqlstate.start_with?('08') && sqlstate != '40003' &&
      result.error_field(PG::Result::PG_DIAG_SEVERITY_NONLOCALIZED) == 'ERROR' &&
      !db.pg.finished? && db.pg.status == PG::CONNECTION_OK && db.pg.transaction_status == PG::PQTRANS_IDLE
  end

  def insert(db, draft)
    now = insert_time
    attributes = draft.attributes.symbolize_keys.slice(:account_id, :target_account_id, :show_reblogs, :notify, :languages, :uri)
    # Rails truncates, whereas PostgreSQL rounds a text timestamp bind.
    time = now.getutc.floor(6)
    id = Queries::InsertFollow.call(db, **attributes, created_at: time, updated_at: time)
    raise Mastodon::Persistence::RecordNotSaved.new('Follow INSERT returned no ID', draft) unless id

    Follow.instantiate(draft.attributes.merge('id' => id, 'created_at' => now, 'updated_at' => now)).tap { |follow| attach_accounts(follow) }
  end

  def insert_time
    pool = Follow.connection_pool
    # Rails borrows a connection to check its clock's timezone. Only skip the
    # borrow when there is no active adapter or per-connection override and the
    # Rails default is UTC. Keep the timestamp at the INSERT checkpoint.
    if !pool.active_connection? && pool.db_config.configuration_hash[:default_timezone].nil? && ActiveRecord.default_timezone == :utc
      Time.now.utc
    else
      Follow.current_time_from_proper_timezone
    end
  end

  def attach_accounts(follow)
    follow.association(:account).target = @actor
    follow.association(:target_account).target = @target
  end

  def increment(db, account, query)
    row = query.call(db, account_id: account.id)
    return unless account.association(:account_stat).loaded?

    # Account#increment_count! reloads an already-loaded stat (including the
    # actor's stat from validation). Use RETURNING on this lease so it sees
    # the uncommitted value and preserves the cached object's identity.
    account.account_stat.init_with_attributes(AccountStat.attributes_builder.build_from_database(row.to_h.stringify_keys))
  end

  def clear_query_cache
    ActiveRecord::Base.clear_query_caches_for_current_thread if Follow.connection_pool.dirties_query_cache
  end
end
