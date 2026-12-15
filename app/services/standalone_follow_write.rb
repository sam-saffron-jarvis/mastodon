# frozen_string_literal: true

# Fresh open-local API follows only. A nil result leaves Account#follow! on
# the normal finder/save path; failures after attempting a write propagate.
class StandaloneFollowWrite
  Queries = NativeGraphWriteQueries

  def initialize(actor, target, read_source: nil)
    @actor = actor
    @target = target
    @read_source = read_source
  end

  def supported?
    return false unless HomeTimelineDatabase.follow_creation_writer_available?
    if Mastodon::QsqlRuntime.ar_free?
      return false unless Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?
    end
    return false unless [Account, Follow, AccountStat].none? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }
    return false unless [@actor, @target].all? { |account| ordinary_account?(account) }
    return false if @actor.association_cached?(:active_relationships) && @actor.association(:active_relationships).loaded?

    @actor.id != @target.id && !@actor.silenced? && !@target.locked? && !@target.activitypub?
  end

  def inserted?
    @inserted == true
  end

  def find_or_create!(scope, pair)
    return unless scope.instance_of?(Follow::Collection) && !scope.loaded? &&
                  scope.parts == [:account_id] && scope.binds == { account_id: @actor.id } && pair == { target_account: @target }

    # This is a separate finder from FollowService's existence check. A hit
    # is not an insert race and must not re-run create validation or quota.
    existing = if @read_source
                 @read_source.find_pair(scope, pair, @actor, @target) { scope.find_by(pair) }
               else
                 scope.find_by(pair)
               end
    existing || create!(scope.build(pair)) { scope.find_by!(pair) }
  end

  private

  def create!(draft)
    attach_accounts(draft)
    return unless draft.rate_limit? && !draft.bypass_follow_limit? && draft.uri.nil? && !draft.readonly?
    return unless draft.languages.nil? || draft.languages.all? { |language| sql_text?(language) }

    follow = HomeTimelineDatabase.with_follow_creation_writer { |db| persist(db, draft) }
    # Rails recovers a unique-index race with a new finder, not a second
    # insert. If the winner was deleted in the meantime, find_by! raises.
    return yield if follow == :conflict
    return unless follow

    follow.complete_standalone_insert!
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
    rate_limiter = RateLimiter.new(@actor, family: :follows)
    insert_pending = rate_recorded = commit_pending = committed = false
    actor_stat = target_stat = nil

    follow = db.transaction do
      raise Mastodon::Persistence::RecordInvalid, draft unless valid_draft?(db, draft)
      next unless sql_text?(draft.uri)

      insert_pending = true
      follow = insert(db, draft)
      insert_pending = false
      rate_limiter.record!
      rate_recorded = true
      actor_stat = Queries::IncrementFollowingCount.call(db, account_id: @actor.id)
      target_stat = Queries::IncrementFollowersCount.call(db, account_id: @target.id)
      commit_pending = true
      follow
    end
    committed = true
    refresh_loaded_stat(@actor, actor_stat) if actor_stat
    refresh_loaded_stat(@target, target_stat) if target_stat
    follow
  rescue Qsql::TransactionRolledBack
    commit_pending = false # COMMIT replied with ROLLBACK.
    raise
  rescue PG::Error, Mastodon::Persistence::Error => e
    pg_error = e.is_a?(PG::Error) ? e : e.cause
    raise unless pg_error.is_a?(PG::Error)

    commit_pending = false if commit_pending && rejected_commit?(db, pg_error)
    if insert_pending && pg_error.is_a?(PG::UniqueViolation) &&
       pg_error.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == 'index_follows_on_account_id_and_target_account_id'
      return :conflict
    end
    raise unless e.equal?(pg_error)

    raise Mastodon::Persistence::ConnectionFailed, e.message if e.is_a?(PG::ConnectionBad)

    Account.translate_errors { raise e }
  ensure
    # Before COMMIT is sent the transaction cannot commit. After an unknown
    # outcome, leave the recorded charge alone, don't invalidate, don't retry.
    rate_limiter.rollback! if rate_recorded && !committed && !commit_pending
  end

  def valid_draft?(db, draft)
    reader = lambda do |account|
      association = account.association(:account_stat)
      unless association.loaded?
        row = NativeFollowReadQueries::FindAccountStat.call(db, account_id: account.id)
        account.preload_account_stat(AccountStat.instantiate(row&.stat_attributes))
      end
      association.target || account.build_account_stat
    end
    @actor.with_account_stat_reader(reader) { draft.valid_for_standalone_write?(typed_pair: true, pair_read_db: db) }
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
    attributes = draft.attributes.symbolize_keys.slice(:account_id, :target_account_id, :show_reblogs, :notify, :languages, :uri)
    time = Time.current.utc.floor(6)
    id = Queries::InsertFollow.call(db, **attributes, created_at: time, updated_at: time)
    raise Mastodon::Persistence::RecordNotSaved.new('Follow INSERT returned no ID', draft) unless id

    Follow.instantiate(draft.attributes.merge('id' => id, 'created_at' => time, 'updated_at' => time)).tap { |follow| attach_accounts(follow) }
  end

  def attach_accounts(follow)
    follow.account = @actor
    follow.target_account = @target
  end

  def refresh_loaded_stat(account, row)
    return unless account.association(:account_stat).loaded?

    account.account_stat.init_with_attributes(row.to_h.stringify_keys)
  end
end
