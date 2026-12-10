# frozen_string_literal: true

# Read substitutions only. The author is loaded lazily as in stock, and block
# results are never cached across policy checkpoints.
module NativeReblogReads
  class Policy < StatusPolicy
    private

    def author
      association = record.association(:account)
      unless association.loaded? || association.target
        account = NativeReblogReads.load_author(record.account_id)
        NativeApiAuth.preload(record, :account, account) if account
      end
      super
    end

    def author_blocking?
      native_blocked?(author, current_account) { super }
    end

    def blocking_author?
      native_blocked?(current_account, author) { super }
    end

    def native_blocked?(blocker, blocked)
      # Respect any relationship maps supplied by stock callers. The normal
      # bearer owner has none at either of these authorization checkpoints.
      if blocker&.local? && blocked&.local? && !current_account.instance_variable_get(:@preloaded_relations)
        result = NativeReblogReads.blocked?(blocker, blocked)
        return result unless result.nil?
      end

      yield
    end
  end

  module_function

  def load(id)
    return unless kept_status_scope? && matching_models?(Status, Account) && !Account.default_scopes?

    row = HomeTimelineDatabase.read_status_creation(Status) { |db| NativeReblogReadQueries::Target.call(db, id: id.to_i, visibility: Status.visibilities.fetch('public')) }
    NativeApiAuth.instantiate(Status, row.to_h.stringify_keys) if row
  end

  def find_owned(account, id)
    return unless kept_status_scope? && matching_models?(Status, Account) && !Account.default_scopes?
    return unless account.instance_of?(Account) && account.local? && !account.strict_loading? && !account.association_cached?(:statuses)
    return unless account.method(:statuses).owner.equal?(Account.send(:generated_association_methods))

    reflection = Account.reflect_on_association(:statuses)
    return unless reflection.klass == Status && !reflection.has_scope? && !reflection.through_reflection? &&
                  reflection.foreign_key == 'account_id' && reflection.active_record_primary_key == 'id'

    # Wrap a successful miss so the caller does not repeat the same lookup.
    result = HomeTimelineDatabase.read_status_creation(Status) do |db|
      [NativeReblogReadQueries::OwnedBoost.call(db, account_id: account.id, reblog_of_id: id.to_i)]
    end
    return unless result

    [result.first && NativeApiAuth.instantiate(Status, result.first.to_h.stringify_keys)]
  end

  def load_author(id)
    return unless matching_models?(Account) && !Account.default_scopes?

    row = HomeTimelineDatabase.read_status_creation(Account) { |db| NativeReblogReadQueries::Author.call(db, id:) }
    NativeApiAuth.instantiate(Account, row.attributes) if row
  end

  def blocked?(blocker, blocked)
    return unless matching_models?(Block) && !Block.default_scopes?
    return unless [blocker, blocked].all? { |account| account.instance_of?(Account) && account.persisted? && !account.strict_loading? }
    return if blocker.association_cached?(:block_relationships)

    HomeTimelineDatabase.read_status_creation(Block) { |db| NativeReblogReadQueries::Blocked.call(db, account_id: blocker.id, target_account_id: blocked.id) }
  end

  def kept_status_scope?
    ActiveRecord.query_transformers.empty? && Status.scope_for_association.values == Status.unscoped.recent.kept.values
  end
  private_class_method :kept_status_scope?

  def matching_models?(*models)
    pool = ApplicationRecord.connection_pool
    models.all? { |model| model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope }
  end
  private_class_method :matching_models?
end
