# frozen_string_literal: true

# Match stock policy checkpoints, including the Rails query-cache snapshot
# shared by the controller's show check and the service's reblog check.
module NativeReblogReads
  class Policy < StatusPolicy
    private

    def author
      association = record.association(:account)
      unless association.loaded? || association.target
        account = NativeReblogReads.load_author(record.account_id)
        # This is a display/policy account without its private signing key.
        # Distribution and notification workers still reload their own rows.
        NativeApiAuth.preload(record, :account, account) if account
      end
      super
    end

    def author_blocking?
      return super unless author.local? && current_account&.local?

      current_account.blocked_by?(author, source: NativeQuoteBlockReads)
    end

    def blocking_author?
      return super unless current_account&.local? && author.local?

      current_account.blocking?(author, source: NativeQuoteBlockReads)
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

  def kept_status_scope?
    return false unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    ActiveRecord.query_transformers.empty? && Status.scope_for_association.values == Status.unscoped.recent.kept.values
  end
  private_class_method :kept_status_scope?

  def matching_models?(*models)
    return false unless defined?(ApplicationRecord) && ApplicationRecord.respond_to?(:connection_pool) && models.all? { |model| model.respond_to?(:connection_pool) }
    pool = ApplicationRecord.connection_pool
    models.all? { |model| model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope }
  end
  private_class_method :matching_models?
end
