# frozen_string_literal: true

module AccountMerge::Transfer
  # Lock both owners in ID order. The foreign keys on member rows then keep
  # concurrent inserts from filling a slot between NOT EXISTS and UPDATE.
  # A membership present on both accounts stays with the duplicate for cleanup.
  def self.call(from_id:, into:)
    raise ArgumentError, 'cannot merge an account into itself' if from_id == into

    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _tx|
      ids = AccountMerge::Queries::LockAccounts.call(db, from_id:, into:)
      raise Mastodon::Persistence::RecordNotFound unless ids.size == 2

      now = Time.now.utc
      AccountMerge::Queries::MentionRecipients.call(db, from_id:, into:, now:)
      StatusPins::Queries::Transfer.call(db, from_id:, into:, now:)
      AccountMerge::Queries::BlockedEmailReferences.call(db, from_id:, into:, now:)
      AccountMerge::Queries::WarningSubjects.call(db, from_id:, into:, now:)
      AccountMerge::Queries::AppealAuthors.call(db, from_id:, into:, now:)
      AccountMerge::Queries::ModerationNoteSubjects.call(db, from_id:, into:, now:)
      AccountMerge::Queries::ModerationNoteAuthors.call(db, from_id:, into:, now:)
      AccountMerge::Queries::ListMemberships.call(db, from_id:, into:)
      AccountMerge::Queries::DeletionRequests.call(db, from_id:, into:, now:)
      AccountMerge::Queries::Collections.call(db, from_id:, into:, now:)
      AccountMerge::Queries::CollectionMemberships.call(db, from_id:, into:, now:)
    end
  end
end
