# frozen_string_literal: true

# Only read substitutions. FollowService and Follow still own the mutation.
module NativeFollowReads
  def self.target(actor_id, target_id)
    return unless supported?(Account, User)

    row = direct_read do |db|
      NativeFollowReadQueries::Target.call(db, actor_id:, target_id:, activitypub_protocol: Account.protocols.fetch('activitypub'))
    end
    return unless row

    NativeApiAuth.instantiate(Account, row.account_attributes).tap do |account|
      NativeApiAuth.preload(account, :user, NativeApiAuth.instantiate(User, row.user_attributes))
    end
  end

  def self.blocking?(owner, other)
    return yield unless policy_account?(owner) && policy_account?(other)
    return yield unless ordinary_owner_scope?(owner.block_relationships, Block::Collection, owner.id)

    result = policy_read { |db| NativeFollowReadQueries::Blocking.call(db, account_id: owner.id, target_account_id: other.id) }
    result.nil? ? yield : result
  end

  def self.domain_blocking?(owner, domain)
    return yield unless policy_account?(owner) && domain.nil?

    result = policy_read { |db| NativeFollowReadQueries::DomainBlockingLocal.call(db, account_id: owner.id) }
    result.nil? ? yield : result
  end

  def self.following_anyone?(owner)
    return yield unless policy_account?(owner) && ordinary_unloaded_follow_association?(owner)

    result = policy_read { |db| NativeFollowReadQueries::FollowingAnyone.call(db, account_id: owner.id) }
    result.nil? ? yield : result
  end

  def self.following?(actor, target, standalone: false)
    if standalone
      return yield unless policy_account?(actor) && policy_account?(target) && ordinary_unloaded_follow_association?(actor)

      result = policy_read { |db| HomeStatusPageQueries::Follows.call(db, account_id: actor.id, target_account_id: target.id) }
      return result.nil? ? yield : result
    end

    return yield unless policy_account?(actor) && policy_account?(target) && ordinary_unloaded_follow_association?(actor) && supported?(Follow)

    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPageQueries::Follows.call(db, account_id: actor.id, target_account_id: target.id)
    end
  end

  def self.requested?(actor, target)
    return yield unless policy_account?(actor) && policy_account?(target)

    result = policy_read { |db| FollowRequestQueries::Exists.call(db, account_id: actor.id, target_account_id: target.id) }
    result.nil? ? yield : result
  end

  def self.find_pair(scope, pair, actor, target)
    return yield unless policy_account?(actor) && policy_account?(target) && ordinary_unloaded_follow_association?(actor)

    # Only the exact owner scope is interchangeable with the pair query.
    # Extra predicates, ordering, limits, or loaded data stay with the caller.
    return yield unless ordinary_owner_scope?(scope, Follow::Collection, actor.id) && pair == { target_account: target }

    # Distinguish an actual pair miss from a declined or recoverable read.
    result = policy_read do |db|
      row = NativeFollowReadQueries::FindPair.call(db, account_id: actor.id, target_account_id: target.id)
      [materialize_pair(row, actor, target)]
    end
    result.nil? ? yield : result.first
  end

  def self.materialize_pair(row, actor, target)
    Follow.instantiate(row&.follow_attributes)&.tap do |follow|
      follow.account = actor
      follow.target_account = target
    end
  end
  private_class_method :materialize_pair

  def self.list_ids(actor, target)
    return yield unless policy_account?(actor) && policy_account?(target)

    ListQueries.translate_errors do
      policy_read { |db| ListQueries::OwnedIdsWithMember.call(db, account_id: actor.id, target_id: target.id) }
    end || yield
  end

  def self.relationships(target, actor_id, standalone: false, **)
    return unless supported?(Account, Follow, Block, AccountPin, AccountNote)
    return if standalone && (!supported?(AccountDomainBlock) || !uncached?(Account))

    Presenter.new([target], actor_id, standalone:, **)
  end

  def self.ordinary_unloaded_follow_association?(account)
    !account.strict_loading? && !account.association_cached?(:active_relationships) &&
      ordinary_owner_scope?(account.active_relationships, Follow::Collection, account.id)
  end
  private_class_method :ordinary_unloaded_follow_association?

  def self.ordinary_owner_scope?(scope, collection_class, owner_id)
    scope.instance_of?(collection_class) && !scope.loaded? && scope.parts == [:account_id] && scope.binds == { account_id: owner_id }
  end
  private_class_method :ordinary_owner_scope?

  def self.policy_account?(account)
    account.instance_of?(Account) && account.persisted? && account.local? && !account.readonly? && !account.has_changes_to_save? && !account.marked_for_destruction?
  end
  private_class_method :policy_account?

  def self.uncached?(_model)
    return true if Mastodon::QsqlRuntime.ar_free?

    pool = ApplicationRecord.connection_pool
    !pool.query_cache_enabled || pool.query_cache.empty?
  end
  private_class_method :uncached?

  def self.policy_read(&block)
    return unless supported?(Account, Block, AccountDomainBlock, Follow, AccountStat) && HomeTimelineDatabase.follow_creation_writer_available?

    direct_read(&block)
  end
  private_class_method :policy_read

  def self.direct_read
    return unless HomeTimelineDatabase.direct_available? && uncached?(Account)

    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      yield db
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      nil
    end
  end
  private_class_method :direct_read

  def self.supported?(*models)
    return false if DatabaseHelper.replica_enabled?
    return false if models.any? { |model| model.try(:current_scope) || model.try(:global_current_scope) || model.try(:default_scopes?) }

    if Mastodon::QsqlRuntime.ar_free?
      Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?
    else
      return false unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes && ApplicationRecord.current_shard == :default

      # The qsql models have no AR pool. Only the Rails test/legacy adapter
      # owns one; don't leave it for a second connection during a transaction.
      pool = ApplicationRecord.connection_pool
      pool.equal?(ActiveRecord::Base.connection_pool) && !pool.active_connection&.transaction_open?
    end
  end
  private_class_method :supported?

  # Unlike the browser batch, graph writes must retain the stock cache phases
  # and write-response overrides. Only replace the cold per-account SQL reads.
  class Presenter < AccountRelationshipsPresenter
    def initialize(*args, standalone:, **)
      @standalone = standalone
      super(*args, **)
    end

    private

    def cold_map(kind)
      return {} if @uncached_account_ids.empty?

      @native_maps ||= read_cold_maps
      @native_maps.fetch(kind)
    end

    def read_cold_maps
      read = lambda do |db|
        rows = NativePolledReadQueries::Relationships.call(db, viewer_id: @current_account_id, ids: @uncached_account_ids)
        NativeAccountRelationshipsPresenter.maps(rows)
      end

      maps = NativeFollowReads.send(:direct_read, &read) if @standalone
      maps || Qsql.source.with(connection_owner: ApplicationRecord, &read)
    end

    def cold_domain_blocks(domains)
      # A local target contributes no domain. Keep the parent's domain cache
      # read/write phases; only the empty database predicate is redundant.
      return [] if @standalone && domains.empty?

      super
    end
  end
  private_constant :Presenter
end
