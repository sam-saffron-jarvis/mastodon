# frozen_string_literal: true

# Only read substitutions. FollowService and Follow still own the mutation.
module NativeFollowReads
  def self.target(actor_id, target_id)
    return unless supported?(Account, User)

    row = HomeTimelineDatabase.read_status_creation(Account) do |db|
      NativeFollowReadQueries::Target.call(db, actor_id:, target_id:, activitypub_protocol: Account.protocols.fetch('activitypub'))
    end
    return unless row

    NativeApiAuth.instantiate(Account, row.account_attributes).tap do |account|
      NativeApiAuth.preload(account, :user, NativeApiAuth.instantiate(User, row.user_attributes))
    end
  end

  def self.blocking?(owner, other)
    return yield unless policy_account?(owner) && policy_account?(other)

    result = policy_read(Block) { |db| NativeFollowReadQueries::Blocking.call(db, account_id: owner.id, target_account_id: other.id) }
    result.nil? ? yield : result
  end

  def self.domain_blocking?(owner, domain)
    return yield unless policy_account?(owner) && domain.nil?

    result = policy_read(AccountDomainBlock) { |db| NativeFollowReadQueries::DomainBlockingLocal.call(db, account_id: owner.id) }
    result.nil? ? yield : result
  end

  def self.following_anyone?(owner)
    return yield unless policy_account?(owner) && ordinary_unloaded_follow_association?(owner)

    result = policy_read(Follow) { |db| NativeFollowReadQueries::FollowingAnyone.call(db, account_id: owner.id) }
    result.nil? ? yield : result
  end

  def self.following?(actor, target, standalone: false)
    if standalone
      return yield unless policy_account?(actor) && policy_account?(target) && ordinary_unloaded_follow_association?(actor)

      result = policy_read(Follow) { |db| HomeStatusPageQueries::Follows.call(db, account_id: actor.id, target_account_id: target.id) }
      return result.nil? ? yield : result
    end

    return yield unless actor.persisted? && target.persisted? && supported?(Follow)

    Qsql.source.with(connection_owner: Follow) do |db|
      HomeStatusPageQueries::Follows.call(db, account_id: actor.id, target_account_id: target.id)
    end
  end

  def self.requested?(actor, target)
    return yield unless policy_account?(actor) && policy_account?(target)

    result = policy_read(ApplicationRecord) { |db| FollowRequestQueries::Exists.call(db, account_id: actor.id, target_account_id: target.id) }
    result.nil? ? yield : result
  end

  def self.find_direct_pair(actor, target)
    return unless policy_account?(actor) && policy_account?(target) && supported?(Follow)
    return unless ordinary_unloaded_follow_association?(actor) && !actor.strict_loading?
    association = actor.association(:active_relationships)
    return unless association.target.empty? && !association.reflection.strict_loading?
    return unless Follow._find_callbacks.empty? && Follow._initialize_callbacks.empty?

    # A plain, unloaded has-many adds only the owner predicate. Avoid asking
    # Rails to build its alias-tracked scope unless the direct pair read declines.
    result = policy_read(Follow) do |db|
      [NativeFollowReadQueries::FindPair.call(db, account_id: actor.id, target_account_id: target.id)]
    end
    return unless result

    [materialize_pair(result.first, actor.association(:active_relationships))]
  end

  def self.find_pair(scope, pair, actor, target)
    return yield unless policy_account?(actor) && policy_account?(target) && supported?(Follow)

    association = actor.association(:active_relationships)
    return yield if association.loaded? || !scope.try(:proxy_association).equal?(association) || scope.klass != Follow || pair != { target_account: target }

    # Keep every relation modifier except create_with, which only affects the
    # draft. In particular, a caller's select, predicate or cache opt-out is
    # not interchangeable with the ordinary active_relationships finder.
    return yield unless scope.values.except(:create_with) == Follow.where(account_id: actor.id).values

    result = policy_read(Follow) do |db|
      [NativeFollowReadQueries::FindPair.call(db, account_id: actor.id, target_account_id: target.id)]
    end
    return yield unless result

    materialize_pair(result.first, association)
  end

  def self.materialize_pair(row, association)
    NativeApiAuth.instantiate(Follow, row&.follow_attributes)&.tap do |follow|
      association.set_inverse_instance_from_queries(follow)
      association.set_strict_loading(follow)
    end
  end
  private_class_method :materialize_pair

  def self.load_account_stat(db, account)
    association = account.association(:account_stat)
    return if association.loaded? || account.strict_loading?
    return unless policy_account?(account) && association.klass == AccountStat && !association.reflection.has_scope? && !association.disable_joins
    return unless supported?(Account, AccountStat) && HomeTimelineDatabase.status_creation_reader_available?(AccountStat)

    # Use the held writer, idle for the boot-proven validator or already in
    # the write transaction otherwise. The first counter access stays here.
    row = NativeFollowReadQueries::FindAccountStat.call(db, account_id: account.id)
    stat = NativeApiAuth.instantiate(AccountStat, row&.stat_attributes)
    if stat
      association.set_inverse_instance(stat)
      association.set_strict_loading(stat)
    end
    # A miss leaves a loaded nil. Account#account_stat still builds the same
    # unsaved default row, which the counter upsert can refresh in place.
    association.target = stat
  end

  def self.list_ids(actor, target)
    return yield unless policy_account?(actor) && policy_account?(target)

    ListQueries.translate_errors do
      policy_read(ApplicationRecord) { |db| ListQueries::OwnedIdsWithMember.call(db, account_id: actor.id, target_id: target.id) }
    end || yield
  end

  def self.relationships(target, actor_id, standalone: false, **)
    return unless supported?(Account, Follow, Block, AccountPin, AccountNote)
    return if standalone && (!supported?(AccountDomainBlock) || !uncached?(Account))

    Presenter.new([target], actor_id, standalone:, **)
  end

  def self.ordinary_unloaded_follow_association?(account)
    association = account.association(:active_relationships) if account.association_cached?(:active_relationships)
    return false if association&.loaded?

    # Do not construct an association just to ask if it is loaded. For this
    # plain has-many, the owner key and foreign key are each a single column;
    # the pair predicate doesn't need the Follow primary key. Rails still
    # discovers it when the real association scope or a Follow record needs it.
    reflection = association ? association.reflection : Account.reflect_on_association(:active_relationships)
    reflection&.macro == :has_many && !reflection.through_reflection? && reflection.scope.nil? &&
      reflection.klass == Follow && Follow.table_name == 'follows' && reflection.options[:as].nil? && !reflection.options[:disable_joins] &&
      reflection.foreign_key == 'account_id' && reflection.active_record_primary_key == 'id' && reflection.inverse_of&.name == :account
  end
  private_class_method :ordinary_unloaded_follow_association?

  def self.policy_account?(account)
    account.instance_of?(Account) && account.persisted? && account.local? && !account.readonly? && !account.has_changes_to_save? && !account.marked_for_destruction?
  end
  private_class_method :policy_account?

  def self.uncached?(model)
    pool = model.connection_pool
    !pool.query_cache_enabled || pool.query_cache.empty?
  end
  private_class_method :uncached?

  def self.policy_read(model, &block)
    return unless supported?(Account, Block, AccountDomainBlock, Follow, AccountStat, model) && HomeTimelineDatabase.follow_creation_writer_available?

    # Don't bypass or flush a request's existing Active Record snapshot, or
    # jump to a different session when a caller already holds the writer.
    owner = model == AccountDomainBlock ? ApplicationRecord : model
    HomeTimelineDatabase.read_status_creation(owner, &block)
  end
  private_class_method :policy_read

  def self.supported?(*models)
    return false if Mastodon::QsqlRuntime.ar_free?
    return false if DatabaseHelper.replica_enabled? || ApplicationRecord.current_role != :writing || ApplicationRecord.current_preventing_writes
    return false unless ApplicationRecord.current_shard == :default

    pool = ApplicationRecord.connection_pool
    return false unless pool.equal?(ActiveRecord::Base.connection_pool) && !pool.active_connection&.transaction_open?

    models.all? do |model|
      # These named qsql readers use the primary owner checked above and
      # cannot carry a relation scope of their own.
      next true if [AccountDomainBlock, AccountNote, AccountPin].include?(model)

      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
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

      maps = HomeTimelineDatabase.read_status_creation(Account, &read) if @standalone
      maps || Qsql.source.with(connection_owner: Account, &read)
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
