# frozen_string_literal: true

# Call only through Api::NativeWriteExperiment, outside an open transaction.
# A falsey result means no write or callback effects have happened.
class NativeGraphWrite
  Queries = NativeGraphWriteQueries
  FOLLOW_OPTIONS = %w(show_reblogs notify languages).freeze
  private_constant :FOLLOW_OPTIONS

  def initialize(account)
    @account = account
  end

  # FollowService admits only existing open-local edits after its policy checks.
  # Account#follow! has already applied the supplied options with AR's casting.
  def update_follow_options(follow, target)
    changes = follow.changes_to_save.transform_values(&:last)
    return if changes.empty? || (changes.keys - FOLLOW_OPTIONS).any? || follow.readonly? || Follow.current_scope
    return unless follow.account_id == @account.id && follow.target_account_id == target.id
    return unless follow.languages.nil? || follow.languages.all? { |language| sql_text?(language) }

    binds = changes.symbolize_keys
    updated = Qsql.source.transaction(connection_owner: Follow) do |db|
      raise Mastodon::Persistence::RecordInvalid, follow unless follow.valid?

      follow.updated_at = Time.current.utc.floor(6)
      Queries::UpdateFollowOptions.variant(*binds.keys).call(db, id: follow.id, **relationship(target), now: follow.updated_at, **binds)
    end

    follow.changes_applied
    if updated
      # The outer-transaction guard makes this the commit boundary. Match
      # Follow's local after_commit order; there is no local followers hash delete.
      invalidate_relationship(target)
      Rails.cache.delete("follow_recommendations/#{@account.id}")
    end

    # Zero rows is a successful no-op (e.g. concurrent removal after the
    # finder), like AR's UPDATE by id. Do not go back through find-or-create.
    follow
  end

  def note(target, comment)
    return unless comment.nil? || sql_text?(comment)

    pair = relationship(target)
    if comment.blank?
      deleted = query(Queries::DeleteNote, **pair)
      invalidate_relationship(target) if deleted
      return true
    end

    note = AccountNote.find_pair(@account.id, target.id) || AccountNote.new(account: @account, target_account: target)
    note.comment = comment
    return true unless note.changed?
    return unless note.valid?

    now = Time.current.floor(6)
    if note.new_record?
      return unless query(Queries::InsertNote, **pair, comment: note.comment, now:)
    elsif !query(Queries::UpdateNote, id: note.id, comment: note.comment, now:)
      # As with a stock UPDATE by id, a concurrent delete is a no-op.
      return true
    end

    invalidate_relationship(target)
    true
  end

  def block_domain(domain)
    return unless sql_text?(domain) && domain.present?

    # Stock first looks up the raw key, then normalizes on validation. Do not
    # conflate a normalized duplicate with an exact match on the raw key.
    return true if AccountDomainBlock.blocked_exact?(@account.id, domain)

    block = AccountDomainBlock.new(account_id: @account.id, domain:)
    return unless block.valid? && block.domain == domain
    return unless query(Queries::InsertDomainBlock, account_id: @account.id, domain:, now: Time.current)

    invalidate_domain_block(domain)
    true
  end

  def unblock_domain(domain)
    return unless sql_text?(domain)

    normalized_domain = normalized_block_domain(domain)
    return unless sql_text?(normalized_domain)

    deleted = query(Queries::DeleteDomainBlock, account_id: @account.id, domain: normalized_domain)
    invalidate_domain_block(normalized_domain) if deleted
    true
  end

  def endorse(target)
    pair = relationship(target)
    return true if AccountPin.find_pair(@account.id, target.id)

    # Only creation checks whether the actor follows the target; an existing
    # pin remains a no-op even if the relationship is no longer present.
    return unless AccountPin.new(account: @account, target_account: target).valid?
    return unless query(Queries::InsertPin, **pair, now: Time.current)

    invalidate_relationship(target)
    true
  end

  def unendorse(target)
    deleted = query(Queries::DeletePin, **relationship(target))
    invalidate_relationship(target) if deleted
    true
  end

  private

  def normalized_block_domain(domain)
    @account.normalized_domain(domain)
  rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError
    nil
  end

  def sql_text?(value)
    value.is_a?(String) && value.valid_encoding? && !value.include?("\0")
  end

  # Mirrors AccountDomainBlock's after_commit cache invalidation.
  def invalidate_domain_block(domain)
    Rails.cache.delete("exclude_domains_for:#{@account.id}")
    Rails.cache.delete(['exclude_domains', @account.id, domain])
    Rails.cache.delete("follow_recommendations/#{@account.id}")
  end

  def query(statement, **binds)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| statement.call(db, **binds) }
  end

  def relationship(target)
    { account_id: @account.id, target_account_id: target.id }
  end

  # Mirrors RelationshipCacheable#remove_relationship_cache, after the SQL commit.
  def invalidate_relationship(target)
    Rails.cache.delete(['relationships', @account.id, target.id])
    Rails.cache.delete(['relationships', target.id, @account.id])
  end
end
