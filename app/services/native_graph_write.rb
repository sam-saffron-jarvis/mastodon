# frozen_string_literal: true

# Call only through Api::NativeWriteExperiment, outside an open transaction.
# A falsey result means no write or callback effects have happened.
class NativeGraphWrite
  Queries = NativeGraphWriteQueries

  def initialize(account)
    @account = account
  end

  def note(target, comment)
    return unless comment.nil? || (comment.is_a?(String) && comment.valid_encoding? && !comment.include?("\0"))

    pair = relationship(target)
    if comment.blank?
      deleted = query(Queries::DeleteNote, **pair)
      invalidate_relationship(target) if deleted
      return true
    end

    note = @account.account_notes.find_or_initialize_by(target_account: target)
    note.comment = comment
    return true unless note.changed?
    return unless note.valid?

    now = Time.current
    if note.new_record?
      return unless query(Queries::InsertNote, **pair, comment: note.comment, now:)
    elsif !query(Queries::UpdateNote, id: note.id, comment: note.comment, now:)
      # As with a stock UPDATE by id, a concurrent delete is a no-op.
      return true
    end

    invalidate_relationship(target)
    true
  end

  private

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
